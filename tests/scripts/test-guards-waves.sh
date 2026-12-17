#!/usr/bin/env bash
# Implementer no-repeat rule parity, stalled-issues.sh (read-only), and ready-issues.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

BIN="$TMP/bin"
mkdir -p "$BIN"
cat >"$BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${GH_LOG:?}"
if [[ "$1" == "api" ]]; then
  case "$*" in
    *"issues?state=open"*)
      printf '%s\n' "${GH_OPEN_ISSUES:-[]}"
      exit 0
      ;;
    *"pulls?state=open"*)
      printf '%s\n' "${GH_OPEN_PULLS:-[]}"
      exit 0
      ;;
    *"/issues/50"*)
      echo '{"number":50,"state":"closed"}'
      exit 0
      ;;
    *"/issues/51"*)
      echo '{"number":51,"state":"open"}'
      exit 0
      ;;
    *"/issues/52"*)
      echo "404 Not Found" >&2
      exit 1
      ;;
  esac
fi
exit 0
EOF
chmod +x "$BIN/gh"
export PATH="$BIN:$PATH"

# 1. Implementer brief carries the no-repeat rule in both md and toml
RULE_PHRASE="Do not repeat the same failing command or edit: after the second similar failure, change approach"
if grep -Fq "$RULE_PHRASE" "$ROOT/agents/implementer.md" && grep -Fq "$RULE_PHRASE" "$ROOT/.codex/agents/implementer.toml"; then
  ok
else
  bad "implementer no-repeat rule must exist in both md and toml"
fi

# 2. stalled-issues.sh flags stalled state:in-progress without writing state
export GH_LOG="$TMP/stalled.log"; : >"$GH_LOG"
export GH_OPEN_ISSUES='[
  {"number":10,"title":"Stalled task","updated_at":"2026-12-17T10:00:00Z","labels":[{"name":"state:in-progress"}]},
  {"number":11,"title":"Fresh task","updated_at":"2026-12-17T11:45:00Z","labels":[{"name":"state:in-progress"}]},
  {"number":12,"title":"Has open PR","updated_at":"2026-12-17T09:00:00Z","labels":[{"name":"state:in-progress"}]},
  {"number":13,"title":"Pending decision","updated_at":"2026-12-17T09:00:00Z","labels":[{"name":"state:in-progress"},{"name":"human:pending"}]},
  {"number":14,"title":"Epic container","updated_at":"2026-12-17T09:00:00Z","labels":[{"name":"state:in-progress"},{"name":"epic"}]},
  {"number":15,"title":"Todo item","updated_at":"2026-12-17T09:00:00Z","labels":[{"name":"state:todo"}]}
]'
export GH_OPEN_PULLS='[
  {"number":99,"body":"Closes #12","head":{"ref":"feat/12-work"}}
]'
out="$(bash "$ROOT/core/scripts/stalled-issues.sh" --repo o/n --stale-minutes 60 --now 2026-12-17T12:00:00Z 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q '^#10 (120m idle): Stalled task' <<<"$out" && grep -qi 'decision request' <<<"$out" \
  && ! grep -q '#11\|#12\|#13\|#14\|#15' <<<"$out"; then
  ok
else
  bad "stalled-issues should list only #10 with decision suggestion (rc=$rc out=$out)"
fi

# 3. stalled-issues.sh never mutates GitHub (no PATCH/POST/edit/comment)
if ! grep -qE 'PATCH|POST|issue edit|issue comment' "$GH_LOG"; then
  ok
else
  bad "stalled-issues must be read-only (log=$(cat "$GH_LOG"))"
fi

# 4. stalled-issues.sh --json returns exact stalled set
json_out="$(bash "$ROOT/core/scripts/stalled-issues.sh" --repo o/n --stale-minutes 60 --now 2026-12-17T12:00:00Z --json)"
if [[ "$(jq -r '[.[].number] | join(",")' <<<"$json_out")" == "10" ]] \
  && [[ "$(jq -r '.[0].suggested_action' <<<"$json_out")" == "open_decision_request" ]]; then
  ok
else
  bad "stalled-issues --json unexpected: $json_out"
fi

# 5. ready-issues.sh excludes blocked, unreadable blocker, human:pending, epic, and non-todo
export GH_LOG="$TMP/ready.log"; : >"$GH_LOG"
export GH_OPEN_ISSUES='[
  {"number":20,"title":"Ready plain","state":"open","body":"Clear scope","labels":[{"name":"state:todo"}]},
  {"number":21,"title":"Ready closed blocker","state":"open","body":"Blocked by: #50","labels":[{"name":"state:todo"}]},
  {"number":22,"title":"Blocked by open issue","state":"open","body":"Blocked by: #51","labels":[{"name":"state:todo"}]},
  {"number":23,"title":"Blocked by open in list","state":"open","body":"Dependencies: Blocked by: #20","labels":[{"name":"state:todo"}]},
  {"number":24,"title":"Blocked by unreadable","state":"open","body":"Blocked by: #52","labels":[{"name":"state:todo"}]},
  {"number":25,"title":"Pending human","state":"open","body":"Clear","labels":[{"name":"state:todo"},{"name":"human:pending"}]},
  {"number":26,"title":"Epic item","state":"open","body":"Clear","labels":[{"name":"state:todo"},{"name":"epic"}]},
  {"number":27,"title":"In progress","state":"open","body":"Clear","labels":[{"name":"state:in-progress"}]},
  {"number":28,"title":"Fenced example only","state":"open","body":"```md\nBlocked by: #51\n```","labels":[{"name":"state:todo"}]}
]'
out="$(bash "$ROOT/core/scripts/ready-issues.sh" --repo o/n --json)"
rc=$?
nums="$(jq -r '[.[].number] | join(",")' <<<"$out")"
if [[ "$rc" -eq 0 && "$nums" == "20,21,28" ]]; then
  ok
else
  bad "ready-issues expected 20,21,28 got '$nums' (rc=$rc out=$out)"
fi

# 6. ready-issues.sh plain text output
txt_out="$(bash "$ROOT/core/scripts/ready-issues.sh" --repo o/n)"
if grep -q '^#20	Ready plain$' <<<"$txt_out" && grep -q '^#21	Ready closed blocker$' <<<"$txt_out" && grep -q '^#28	Fenced example only$' <<<"$txt_out"; then
  ok
else
  bad "ready-issues plain output unexpected: $txt_out"
fi

printf 'guards-waves: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
