#!/usr/bin/env bash
# F7 — codex-cli 0.165 does not run plugin-bundled hooks. bootstrap seeds a
# project .codex/hooks.json and .relentless/codex-hook.sh that run the plugin's
# Bash guards. This test checks the seed, the shim, and the registered commands.
# No Codex process is started; the live proof is the hexgym run.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

TPL="$ROOT/core/templates/codex/hooks.json"
SHIM="$ROOT/core/templates/codex/codex-hook.sh"

# Template: valid JSON, marker, Bash matcher, both guards through the shim.
if jq -e . "$TPL" >/dev/null 2>&1; then ok; else bad "hooks.json is not valid JSON"; fi
if grep -q 'relentless:owned' "$TPL"; then ok; else bad "hooks.json lacks relentless:owned"; fi
cmds="$(jq -r '.hooks.PreToolUse[] | select(.matcher=="Bash") | .hooks[].command' "$TPL")"
for h in pretool-gh-workflow pretool-reviewer-isolation; do
  if grep -q "codex-hook.sh\" ${h}\$" <<<"$cmds"; then ok; else bad "hooks.json does not register ${h}"; fi
done
if [[ -x "$SHIM" ]]; then ok; else bad "codex-hook.sh is not executable"; fi
if grep -q 'relentless:owned' "$SHIM"; then ok; else bad "codex-hook.sh lacks relentless:owned"; fi

# Fixture: primary checkout plus a worktree with the untracked marker.
git -C "$TMP" init -q -b main primary
git -C "$TMP/primary" -c user.email=t@example.com -c user.name=Test commit -q --allow-empty -m init
git -C "$TMP/primary" worktree add -q -b feat/9-x "$TMP/wt" HEAD
mkdir -p "$TMP/wt/.relentless"
printf '{"issue":9}\n' >"$TMP/wt/.relentless/worktree.json"

payload() { # command cwd [agent_type]
  if [[ -n "${3:-}" ]]; then
    jq -nc --arg c "$1" --arg cwd "$2" --arg agent "$3" \
      '{tool_name:"Bash",tool_input:{command:$c},cwd:$cwd,hook_event_name:"PreToolUse",agent_type:$agent}'
  else
    jq -nc --arg c "$1" --arg cwd "$2" '{tool_name:"Bash",tool_input:{command:$c},cwd:$cwd,hook_event_name:"PreToolUse"}'
  fi
}
run_shim() { # env-root cwd command [agent_type]
  local root="$1" cwd="$2" cmd="$3" agent="${4:-}"
  (cd "$cwd" && payload "$cmd" "$cwd" "$agent" | env -u RELENTLESS_ROLE -u CODEX_THREAD_ROLE -u CLAUDE_AGENT -u AGENT_NAME \
    HOME="$TMP/home" RELENTLESS_ROOT="$root" bash "$SHIM" pretool-reviewer-isolation 2>"$TMP/err")
}

mkdir -p "$TMP/home"
run_shim "$ROOT" "$TMP/wt" "gh pr merge 1 --squash"; rc=$?
if [[ $rc -eq 2 ]] && grep -q 'BLOCKED: implementer' "$TMP/err"; then ok; else bad "shim in worktree rc=$rc (want 2 + BLOCKED)"; fi
run_shim "$ROOT" "$TMP/primary" "cd $TMP/wt && gh pr merge 1 --squash"; rc=$?
if [[ $rc -eq 2 ]]; then ok; else bad "shim cd-into-worktree rc=$rc (want 2)"; fi
run_shim "$ROOT" "$TMP/primary" "gh pr merge 1 --squash"; rc=$?
if [[ $rc -eq 0 ]]; then ok; else bad "shim on main rc=$rc (want 0)"; fi

# Native subagent: cwd stays on the primary checkout. agent_type is the role.
run_shim "$ROOT" "$TMP/primary" "gh pr merge 1 --squash" implementer; rc=$?
if [[ $rc -eq 2 ]] && grep -q 'BLOCKED: implementer' "$TMP/err"; then ok; else bad "shim agent_type implementer on main rc=$rc (want 2 + BLOCKED)"; fi
run_shim "$ROOT" "$TMP/primary" "cd $TMP/wt && gh pr merge 1 --squash" implementer; rc=$?
if [[ $rc -eq 2 ]] && grep -q 'BLOCKED: implementer' "$TMP/err"; then ok; else bad "shim agent_type implementer cd rc=$rc (want 2 + BLOCKED)"; fi
run_shim "$ROOT" "$TMP/primary" "export X=1; cd $TMP/wt && gh pr merge 1 --squash" implementer; rc=$?
if [[ $rc -eq 2 ]] && grep -q 'BLOCKED: implementer' "$TMP/err"; then ok; else bad "shim agent_type implementer export+cd rc=$rc (want 2 + BLOCKED)"; fi

# No RELENTLESS_ROOT: the newest Codex cache directory is used.
mkdir -p "$TMP/home/.codex/plugins/cache/relentless/relentless"
ln -s "$ROOT" "$TMP/home/.codex/plugins/cache/relentless/relentless/9.9.9"
run_shim "" "$TMP/wt" "gh pr merge 1 --squash"; rc=$?
if [[ $rc -eq 2 ]]; then ok; else bad "shim via Codex cache rc=$rc (want 2)"; fi

# No plugin anywhere: warn and allow.
rm -rf "$TMP/home/.codex"
run_shim "" "$TMP/wt" "gh pr merge 1 --squash"; rc=$?
if [[ $rc -eq 0 ]] && grep -q 'plugin not found' "$TMP/err"; then ok; else bad "shim without plugin rc=$rc (want 0 + warning)"; fi

# Unknown hook name: allow.
(payload "true" "$TMP/wt" | bash "$SHIM" no-such-hook 2>/dev/null); rc=$?
if [[ $rc -eq 0 ]]; then ok; else bad "shim unknown hook rc=$rc (want 0)"; fi

# bootstrap: seeded with layers.worktrees on (harness both), skipped with layers off.
mkdir -p "$TMP/bin"
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1" in
  auth) echo "Token scopes: 'repo', 'workflow'"; exit 0 ;;
  repo) if [[ "$*" == *isEmpty* ]]; then echo false; elif [[ "$*" == *defaultBranchRef* ]]; then echo main; fi; exit 0 ;;
  label) exit 0 ;;
  api) echo '{}'; exit 0 ;;
esac
exit 0
GH
chmod +x "$TMP/bin/gh"
for mode in on off; do
  c="$TMP/consumer-$mode"
  git -C "$TMP" init -q -b main "consumer-$mode"
  mkdir -p "$c/.relentless"
  if [[ "$mode" == on ]]; then
    printf '%s\n' '{"base":"main","layers":{"worktrees":true,"review":false,"merge":false}}' >"$c/.relentless/config.json"
  else
    printf '%s\n' '{"base":"main","layers":{"worktrees":false,"review":false,"merge":false}}' >"$c/.relentless/config.json"
  fi
  CODEX_HOME="$TMP/codex-home" PATH="$TMP/bin:$PATH" bash "$ROOT/core/scripts/bootstrap.sh" --repo o/n --workdir "$c" --harness both --apply \
    >"$TMP/boot-$mode.log" 2>&1 || true  # intentional: the log is checked below
  if [[ "$mode" == on ]]; then
    if [[ -f "$c/.codex/hooks.json" && -x "$c/.relentless/codex-hook.sh" ]]; then ok; else bad "bootstrap layers.worktrees=true did not seed the Codex hooks"; fi
    if grep -q 'one-time setup for you' "$TMP/boot-$mode.log" \
      && grep -q 'approve each hook once via /hooks' "$TMP/boot-$mode.log" \
      && grep -q 'regardless of trust' "$TMP/boot-$mode.log" \
      && grep -q 'primary checkout' "$TMP/boot-$mode.log" \
      && grep -q 'not marked trusted' "$TMP/boot-$mode.log" \
      && grep -q 'Setup note for you' "$TMP/boot-$mode.log" \
      && ! grep -q 'guard does not run' "$TMP/boot-$mode.log"; then
      ok
    else
      bad "bootstrap seed warning is not a one-time human setup note"
    fi
  else
    if [[ ! -e "$c/.codex/hooks.json" && ! -e "$c/.relentless/codex-hook.sh" ]]; then ok; else bad "bootstrap layers off seeded the Codex hooks"; fi
    if grep -q 'one-time setup for you' "$TMP/boot-$mode.log" \
      || grep -q 'not marked trusted' "$TMP/boot-$mode.log"; then
      bad "bootstrap layers off printed the Codex hook trust warning"
    else
      ok
    fi
  fi
done

# Trusted checkout: still say hooks need one /hooks approval, and do not claim the path is untrusted.
abs="$(cd "$TMP/consumer-on" && pwd)"
mkdir -p "$TMP/codex-trusted"
cat >"$TMP/codex-trusted/config.toml" <<EOF
[projects."/tmp/other"]
trust_level = "untrusted"

[projects."${abs}"]
trust_level = "trusted"
EOF
CODEX_HOME="$TMP/codex-trusted" PATH="$TMP/bin:$PATH" bash "$ROOT/core/scripts/bootstrap.sh" \
  --repo o/n --workdir "$TMP/consumer-on" --harness both --apply \
  >"$TMP/boot-trusted.log" 2>&1 || true  # intentional: the log is checked below
if grep -q 'one-time setup for you' "$TMP/boot-trusted.log" \
  && grep -q 'approve each hook once via /hooks' "$TMP/boot-trusted.log" \
  && grep -q 'regardless of trust' "$TMP/boot-trusted.log" \
  && grep -q 'primary checkout' "$TMP/boot-trusted.log" \
  && ! grep -q 'not marked trusted' "$TMP/boot-trusted.log" \
  && ! grep -q 'Setup note for you' "$TMP/boot-trusted.log" \
  && ! grep -q 'guard does not run' "$TMP/boot-trusted.log"; then
  ok
else
  bad "bootstrap trusted project warning was wrong"
fi

echo "pass=$PASS fail=$FAIL"
[[ $FAIL -eq 0 ]]
