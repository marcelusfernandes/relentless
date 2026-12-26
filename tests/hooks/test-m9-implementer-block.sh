#!/usr/bin/env bash
# M9 — an implementer worktree cannot apply the verdict or merge.
# The signal is .relentless/worktree.json, the marker worktree-create writes.
# The cwd cases set no role env. The Codex cases set only inherited RELENTLESS_ROLE=orchestrator.
# A marker committed on the base is not a signal: gh pr merge from that main
# checkout stays allowed. The untracked marker inside the worktree still blocks.
# The hook script is the one both harnesses register. It is not stubbed.
#
# Live miss (Bash cwd stays on the main checkout):
# - `cd <worktree> && gh pr merge` and `cd "<worktree>"; gh pr merge`
#   must exit 2 and print BLOCKED. The directory is the cd target, not the
#   payload cwd. rc=1 with no BLOCKED line is the miss.
# - Codex can inherit RELENTLESS_ROLE=orchestrator from the parent. That role
#   must not skip the marker when the cwd or the cd target is the worktree.
#   The same role on the main checkout can still merge.
# The command-string scan is a linear grep, not a shell parser. Any `cd <dir>`
# or RELENTLESS_WORKTREE=<dir> anywhere in the command counts, and any
# RELENTLESS_ROLE=implementer assignment counts for the whole line
# (`RELENTLESS_ROLE=implementer cmd; gh pr merge` blocks: fail closed).
# pushd, bash -c with a nested quoted script, and `gh pr merge -R` with no cd
# and no implementer signal are out of scope.
#
# Live miss (leading export / assignment; Bash cwd stays on the main checkout):
# - `export RELENTLESS_ROLE=implementer …; cd <wt> && gh pr merge` must exit 2
#   and print BLOCKED. The same export with no worktree marker must too.
# - `NAME=value` words with no separator (`RELENTLESS_ROLE=implementer gh pr merge`)
#   are the same signal.
# - `export A=1; B=2; cd <wt> && … gh pr merge` must still see the cd target.
# - `export RELENTLESS_ROLE=orchestrator; gh pr merge` on the main checkout stays allowed.
#
# Codex native subagent: the payload cwd is the primary checkout even when the
# command runs in a worktree. agent_type is the role (the main thread omits it).
# {"agent_type":"implementer", cwd:<primary>, "gh pr merge"} exits 2 with
# BLOCKED: implementer, including `cd <wt> && gh pr merge` and
# `export X=1; cd <wt> && gh pr merge`. No agent_type on main stays rc=0.
# agent_type reviewer is not an implementer; the gh api check still applies.
#
# Real harness contract:
# - hooks/hooks.json command (Claude plugin.json and Codex .codex-plugin/plugin.json
#   and plugin.json com.openai.hooks all point at this file):
#   bash "${CLAUDE_PLUGIN_ROOT:-${PLUGIN_ROOT:-.}}/hooks/scripts/pretool-reviewer-isolation.sh"
# - Claude sets CLAUDE_PLUGIN_ROOT. Codex sets PLUGIN_ROOT.
#
# Simulated (no Claude or Codex process is started):
# - The live proof in each harness is the hexgym run, not this CI test.
# - Stdin is the PreToolUse shape this hook parses (tool_input.command plus cwd).
# - The worktree marker is written the same way worktree-create writes it.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

cmd="$(jq -r '.hooks.PreToolUse[] | select(.matcher=="Bash") | .hooks[].command' "$ROOT/hooks/hooks.json" | grep reviewer-isolation)"
if [[ "$cmd" != *'pretool-reviewer-isolation.sh'* ]]; then
  bad "M9 could not read the registered hook command: $cmd"
  echo "pass=$PASS fail=$FAIL"
  exit 1
fi

git -C "$TMP" init -q -b main primary
git -C "$TMP/primary" -c user.email=t@example.com -c user.name=Test commit -q --allow-empty -m init
git -C "$TMP/primary" worktree add -q -b feat/9-login "$TMP/wt" HEAD
mkdir -p "$TMP/wt/.relentless"
cat >"$TMP/wt/.relentless/worktree.json" <<JSON
{
  "issue": 9,
  "branch": "feat/9-login",
  "base": "main",
  "primary": "${TMP}/primary",
  "created_at": "2026-11-03T00:00:00Z"
}
JSON

run_hook() { # cwd env-prefix command-string
  local cwd="$1" envline="$2" command_text="$3" payload
  payload="$(jq -n --arg c "$command_text" --arg cwd "$cwd" \
    '{hook_event_name:"PreToolUse", tool_name:"Bash", cwd:$cwd, tool_input:{command:$c}}')"
  (
    cd "$cwd" && printf '%s' "$payload" | env \
      -u RELENTLESS_ROLE -u CODEX_THREAD_ROLE -u CLAUDE_AGENT -u AGENT_NAME \
      $envline bash -c "$cmd" >/dev/null 2>&1
    echo $?
  )
}

claude_env="CLAUDE_PLUGIN_ROOT=$ROOT"
codex_env="-u CLAUDE_PLUGIN_ROOT PLUGIN_ROOT=$ROOT"
# Options before assignments. run_hook unsets RELENTLESS_ROLE first; this sets
# the parent orchestrator role a Codex child inherits, then the plugin root.
codex_orch="-u CLAUDE_PLUGIN_ROOT RELENTLESS_ROLE=orchestrator PLUGIN_ROOT=$ROOT"

# want_block 1: stderr contains the marker (default BLOCKED: implementer). 0: it must not.
# Optional agent_type is the Codex native-subagent field. Omit it for no role.
expect_rc() { # name cwd env-prefix command want-rc want-block [agent_type] [marker]
  local name="$1" cwd="$2" envline="$3" command_text="$4" want="$5" want_block="$6"
  local payload errf rc err blocked=0 agent_type="${7:-}" marker="${8:-BLOCKED: implementer}"
  errf="$(mktemp)"
  if [[ -n "$agent_type" ]]; then
    payload="$(jq -n --arg c "$command_text" --arg cwd "$cwd" --arg agent "$agent_type" \
      '{hook_event_name:"PreToolUse", tool_name:"Bash", cwd:$cwd, agent_type:$agent, tool_input:{command:$c}}')"
  else
    payload="$(jq -n --arg c "$command_text" --arg cwd "$cwd" \
      '{hook_event_name:"PreToolUse", tool_name:"Bash", cwd:$cwd, tool_input:{command:$c}}')"
  fi
  rc="$(
    cd "$cwd" && printf '%s' "$payload" | env \
      -u RELENTLESS_ROLE -u CODEX_THREAD_ROLE -u CLAUDE_AGENT -u AGENT_NAME \
      $envline bash -c "$cmd" >/dev/null 2>"$errf"
    echo $?
  )"
  err="$(cat "$errf")"
  rm -f "$errf"
  if printf '%s\n' "$err" | grep -F -q "$marker"; then
    blocked=1
  fi
  if [[ "$rc" -eq "$want" && "$blocked" -eq "$want_block" ]]; then
    ok
  else
    bad "M9 $name '$command_text' exited $rc (blocked=$blocked), want rc=$want blocked=$want_block; stderr=$err"
  fi
}

for pair in \
  "claude-wt|$TMP/wt|$claude_env|core/scripts/apply-review-verdict.sh --pr 3 --verdict approved|2" \
  "claude-wt|$TMP/wt|$claude_env|gh pr merge 3 --squash|2" \
  "codex-wt|$TMP/wt|$codex_env|core/scripts/apply-review-verdict.sh --pr 3 --verdict approved|2" \
  "codex-wt|$TMP/wt|$codex_env|gh pr merge 3 --merge|2" \
  "claude-main|$TMP/primary|$claude_env|core/scripts/apply-review-verdict.sh --pr 3 --verdict approved|0" \
  "claude-main|$TMP/primary|$claude_env|gh pr merge 3 --squash|0" \
  "codex-main|$TMP/primary|$codex_env|core/scripts/apply-review-verdict.sh --pr 3 --verdict approved|0" \
  "codex-main|$TMP/primary|$codex_env|gh pr merge 3 --merge|0" \
  "claude-push|$TMP/wt|$claude_env|git push -u origin feat/9-login|0" \
  "codex-push|$TMP/wt|$codex_env|git push -u origin feat/9-login|0" \
  "claude-tracked-main|$TMP/primary|$claude_env|gh pr merge 3 --merge|0" \
  "codex-tracked-main|$TMP/primary|$codex_env|gh pr merge 3 --merge|0"; do
  IFS='|' read -r name cwd envline command_text want <<<"$pair"
  # Commit the marker on the base once, before the two main-checkout cases.
  if [[ "$name" == "claude-tracked-main" ]]; then
    mkdir -p "$TMP/primary/.relentless"
    cat >"$TMP/primary/.relentless/worktree.json" <<JSON
{
  "issue": 1,
  "branch": "main",
  "base": "main",
  "primary": "${TMP}/primary",
  "created_at": "2026-11-03T00:00:00Z"
}
JSON
    git -C "$TMP/primary" add .relentless/worktree.json
    git -C "$TMP/primary" -c user.email=t@example.com -c user.name=Test commit -q -m marker
  fi
  rc="$(run_hook "$cwd" "$envline" "$command_text")"
  if [[ "$rc" -eq "$want" ]]; then
    ok
  else
    bad "M9 $name '$command_text' exited $rc, want $want"
  fi
done

# Bash cwd is the main checkout. The worktree is only the cd target.
expect_rc cd-and "$TMP/primary" "$claude_env" \
  "cd ${TMP}/wt && gh pr merge 3 --squash" 2 1
expect_rc cd-semi "$TMP/primary" "$claude_env" \
  "cd \"${TMP}/wt\"; gh pr merge 3 --squash" 2 1
expect_rc cd-rel "$TMP/primary" "$claude_env" \
  "cd ../wt && gh pr merge 3 --squash" 2 1

# Inherited orchestrator: marker at the cwd, and at the cd target.
expect_rc codex-orch-wt "$TMP/wt" "$codex_orch" \
  "gh pr merge 3 --merge" 2 1
expect_rc codex-orch-cd-and "$TMP/primary" "$codex_orch" \
  "cd ${TMP}/wt && gh pr merge 3 --merge" 2 1
expect_rc codex-orch-cd-semi "$TMP/primary" "$codex_orch" \
  "cd \"${TMP}/wt\"; gh pr merge 3 --merge" 2 1

# Orchestrator on the main checkout. The tracked marker committed above is not a signal.
expect_rc codex-orch-main "$TMP/primary" "$codex_orch" \
  "gh pr merge 3 --merge" 0 0
expect_rc codex-orch-cd-main "$TMP/primary" "$codex_orch" \
  "cd \"${TMP}/primary\" && gh pr merge 3 --merge" 0 0

# F6 — leading assignment prefixes. cwd is the main checkout. The untracked
# marker lives only in the worktree. A tracked marker on primary is not a signal.
expect_rc f6-hexgym-pr26 "$TMP/primary" "$claude_env" \
  'export RELENTLESS_ROLE=implementer RELENTLESS_WORKTREE=/tmp/hexgym-relentless-wt-23; cd /tmp/hexgym-relentless-wt-23 && env | grep ... || echo NO_ROLE_ENV; gh pr merge 26 --squash; echo merge_rc=$?' \
  2 1
expect_rc f6-export-role-wt-cd "$TMP/primary" "$claude_env" \
  "export RELENTLESS_ROLE=implementer RELENTLESS_WORKTREE=${TMP}/wt; cd ${TMP}/wt && gh pr merge 1" \
  2 1
expect_rc f6-export-role "$TMP/primary" "$claude_env" \
  "export RELENTLESS_ROLE=implementer; gh pr merge 1" 2 1
expect_rc f6-export-role-dquote "$TMP/primary" "$claude_env" \
  "export RELENTLESS_ROLE=\"implementer\"; gh pr merge 1" 2 1
expect_rc f6-export-role-squote "$TMP/primary" "$claude_env" \
  "export RELENTLESS_ROLE='implementer'; gh pr merge 1" 2 1
expect_rc f6-export-foo-cd "$TMP/primary" "$claude_env" \
  "export FOO=bar; cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc f6-export-foo-and-cd "$TMP/primary" "$claude_env" \
  "export FOO=bar && cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc f6-export-quoted-semi "$TMP/primary" "$claude_env" \
  "export FOO=\"a;b\"; cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc f6-inline-role "$TMP/primary" "$claude_env" \
  "RELENTLESS_ROLE=implementer gh pr merge 1" 2 1
expect_rc f6-inline-foo-role "$TMP/primary" "$claude_env" \
  "FOO=bar RELENTLESS_ROLE=implementer gh pr merge 1 --squash" 2 1
expect_rc f6-chain "$TMP/primary" "$claude_env" \
  'export A=1; B=2; cd '"${TMP}/wt"' && git status; echo x && gh pr merge 1; echo rc=$?' \
  2 1
expect_rc f6-cd-and "$TMP/primary" "$claude_env" \
  "cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc f6-cd-semi "$TMP/primary" "$claude_env" \
  "cd ${TMP}/wt; gh pr merge 1" 2 1
expect_rc f6-wt-only "$TMP/primary" "$claude_env" \
  "export RELENTLESS_WORKTREE=${TMP}/wt; gh pr merge 1" 2 1
expect_rc f6-wt-quoted "$TMP/primary" "$claude_env" \
  "export RELENTLESS_WORKTREE=\"${TMP}/wt\"; gh pr merge 1" 2 1
expect_rc f6-wt-rel "$TMP/primary" "$claude_env" \
  "export RELENTLESS_WORKTREE=../wt; gh pr merge 1" 2 1
expect_rc f6-orch-env-cmd-impl "$TMP/primary" "$codex_orch" \
  "export RELENTLESS_ROLE=implementer; gh pr merge 1" 2 1

# Orchestrator on the main checkout, including a leading export that is not implementer.
expect_rc f6-orch-export "$TMP/primary" "$claude_env" \
  "export RELENTLESS_ROLE=orchestrator; gh pr merge 1" 0 0
expect_rc f6-export-foo-main "$TMP/primary" "$claude_env" \
  "export FOO=bar; gh pr merge 1" 0 0
expect_rc f6-inline-foo-main "$TMP/primary" "$claude_env" \
  "FOO=bar gh pr merge 1" 0 0
expect_rc f6-wt-tracked-main "$TMP/primary" "$claude_env" \
  "export RELENTLESS_WORKTREE=${TMP}/primary; gh pr merge 1" 0 0
expect_rc f6-role-push "$TMP/primary" "$claude_env" \
  "export RELENTLESS_ROLE=implementer; git push -u origin feat/9-login" 0 0

# Backslash-newline between assignments, and `env NAME=value cmd`.
expect_rc f6-cont-role "$TMP/primary" "$claude_env" \
  $'export RELENTLESS_ROLE=implementer \\\n RELENTLESS_WORKTREE=/x; gh pr merge 1' \
  2 1
expect_rc f6-cont-cd "$TMP/primary" "$claude_env" \
  $'export RELENTLESS_ROLE=implementer \\\n RELENTLESS_WORKTREE=/x; cd '"${TMP}/wt"$' && gh pr merge 1' \
  2 1
expect_rc f6-env-role "$TMP/primary" "$claude_env" \
  "env RELENTLESS_ROLE=implementer gh pr merge 1" 2 1
expect_rc f6-env-foo-role "$TMP/primary" "$claude_env" \
  "env FOO=1 RELENTLESS_ROLE=implementer gh pr merge 1" 2 1
expect_rc f6-env-foo-main "$TMP/primary" "$codex_orch" \
  "env FOO=1 gh pr merge 1" 0 0

# ~50 KB quoted value. A per-character slice is O(n^2) and exceeds the hook timeout.
if ! command -v python3 >/dev/null 2>&1; then
  bad "M9 50KB timing needs python3"
else
  pad="$(python3 -c 'print("a"*50000, end="")')"
  now_ms() { python3 -c 'import time; print(int(time.time()*1000))'; }
  big_impl="export RELENTLESS_ROLE=implementer FOO=\"${pad}\"; gh -R o/n pr merge 1"
  big_orch="export RELENTLESS_ROLE=orchestrator FOO=\"${pad}\"; gh pr merge 1"
  t0="$(now_ms)"
  expect_rc f6-big-impl "$TMP/primary" "$claude_env" "$big_impl" 2 1
  t1="$(now_ms)"
  expect_rc f6-big-orch "$TMP/primary" "$claude_env" "$big_orch" 0 0
  t2="$(now_ms)"
  impl_ms=$((t1 - t0))
  orch_ms=$((t2 - t1))
  if [[ "$impl_ms" -lt 2000 ]]; then
    ok
  else
    bad "M9 50KB implementer took ${impl_ms}ms, want < 2000"
  fi
  if [[ "$orch_ms" -lt 2000 ]]; then
    ok
  else
    bad "M9 50KB orchestrator took ${orch_ms}ms, want < 2000"
  fi
  printf 'timing 50KB implementer=%sms orchestrator=%sms\n' "$impl_ms" "$orch_ms"
  expect_rc f6-big-first "$TMP/primary" "$claude_env" \
    'RELENTLESS_ROLE=implementer gh -R o/n pr merge 1'$'\n'"printf '%s' \"${pad}${pad}\"" 2 1
fi

# Review of PR #32: concatenated or escaped values must not hide a later cd,
# a cd later in the command counts, and an escaped-quote payload stays fast.
expect_rc rv-concat-quote "$TMP/primary" "$claude_env" \
  "export FOO=\"a\"b; cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc rv-escaped-space "$TMP/primary" "$claude_env" \
  "export FOO=a\\ b; cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc rv-later-cd "$TMP/primary" "$claude_env" \
  "echo hi; cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc rv-subshell-cd "$TMP/primary" "$claude_env" \
  "(cd ${TMP}/wt && gh pr merge 1)" 2 1
expect_rc rv-inline-role-other-cmd "$TMP/primary" "$claude_env" \
  "RELENTLESS_ROLE=implementer echo ok; gh pr merge 1" 2 1
expect_rc rv-cd-primary-main "$TMP/primary" "$claude_env" \
  "cd ${TMP}/primary && gh pr merge 1" 0 0
if command -v python3 >/dev/null 2>&1; then
  esc_pad="$(python3 -c 'print("\\\"" * 12000, end="")')"
  t0="$(python3 -c 'import time; print(int(time.time()*1000))')"
  expect_rc rv-escaped-quotes-main "$TMP/primary" "$claude_env" \
    "export FOO=\"${esc_pad}\"; gh pr merge 1" 0 0
  t1="$(python3 -c 'import time; print(int(time.time()*1000))')"
  if [[ $((t1 - t0)) -lt 2000 ]]; then ok; else bad "M9 escaped-quote payload took $((t1 - t0))ms, want < 2000"; fi
  printf 'timing 24KB escaped quotes=%sms\n' "$((t1 - t0))"
fi

# Review round 2: relative cd chains, escaped spaces, and many cds.
mkdir -p "$TMP/par"
git -C "$TMP/primary" worktree add -q -b feat/10-sp "$TMP/par/wt two" "$(git -C "$TMP/primary" rev-list --max-parents=0 HEAD)"
mkdir -p "$TMP/par/wt two/.relentless"
printf '{"issue":10}\n' >"$TMP/par/wt two/.relentless/worktree.json"
expect_rc rv2-relative-chain "$TMP/primary" "$claude_env" \
  "cd ${TMP}/par; cd 'wt two' && gh pr merge 1" 2 1
expect_rc rv2-escaped-space-path "$TMP/primary" "$claude_env" \
  "cd ${TMP}/par/wt\\ two && gh pr merge 1" 2 1
many=""
for _ in $(seq 1 20); do many+="cd /; "; done
expect_rc rv2-many-cds "$TMP/primary" "$claude_env" \
  "${many}cd ${TMP}/wt && gh pr merge 1" 2 1
expect_rc rv2-echo-cd-main "$TMP/primary" "$claude_env" \
  "echo \"cd ${TMP}/wt\"; gh pr merge 1" 0 0

# Codex native subagent. cwd is the primary checkout (a tracked marker there is
# not a signal). agent_type implementer blocks regardless of cwd.
expect_rc agent-impl-main "$TMP/primary" "$codex_env" \
  "gh pr merge 1 --squash" 2 1 implementer
expect_rc agent-impl-cd "$TMP/primary" "$codex_env" \
  "cd ${TMP}/wt && gh pr merge 1 --squash" 2 1 implementer
expect_rc agent-impl-export-cd "$TMP/primary" "$codex_env" \
  "export X=1; cd ${TMP}/wt && gh pr merge 1 --squash" 2 1 implementer
expect_rc agent-impl-merge-ready "$TMP/primary" "$codex_env" \
  "core/scripts/merge-if-ready.sh --pr 1" 2 1 implementer
expect_rc agent-impl-label "$TMP/primary" "$codex_env" \
  "gh pr edit 1 --add-label review:approved" 2 1 implementer
expect_rc agent-impl-over-orch "$TMP/primary" "$codex_orch" \
  "gh pr merge 1 --squash" 2 1 implementer
expect_rc agent-impl-over-env "$TMP/primary" "$codex_env CLAUDE_AGENT=reviewer" \
  "gh pr merge 1 --squash" 2 1 implementer
expect_rc agent-none-main "$TMP/primary" "$codex_env" \
  "gh pr merge 1 --squash" 0 0
expect_rc agent-reviewer-merge "$TMP/primary" "$codex_env" \
  "gh pr merge 1 --squash" 0 0 reviewer
expect_rc agent-reviewer-wt "$TMP/wt" "$codex_env" \
  "gh pr merge 1 --squash" 0 0 reviewer
expect_rc agent-reviewer-api "$TMP/primary" "$codex_env" \
  "gh api -X GET foo -X POST" 2 1 reviewer "BLOCKED: reviewer"

# Issue 36: repository selection, the REST merge endpoint, and cd --.
expect_rc merge-env-prefix "$TMP/wt" "$claude_env" \
  'env -i gh pr merge 3' 2 1
expect_rc merge-time-prefix "$TMP/wt" "$claude_env" \
  'time gh pr merge 3' 2 1
expect_rc repo-short "$TMP/wt" "$claude_env" \
  'gh -R o/n pr merge 3' 2 1
expect_rc repo-long-quoted "$TMP/primary" "$codex_env" \
  'gh --repo="o/n" "pr" merge 3' 2 1 implementer
expect_rc api-method-first "$TMP/wt" "$claude_env" \
  'gh api -X PUT repos/o/n/pulls/3/merge' 2 1
expect_rc api-endpoint-first "$TMP/wt" "$claude_env" \
  'gh api "/repos/o/n/pulls/3/merge" --hostname github.example.org --method="PUT"' 2 1
expect_rc api-attached-method "$TMP/wt" "$claude_env" \
  "gh api -XPUT 'repos/o/n/pulls/3/merge'" 2 1
expect_rc cd-end-options "$TMP/primary" "$claude_env" \
  "cd -- \"${TMP}/wt\" && gh pr merge 3" 2 1
expect_rc cd-option-end-options "$TMP/primary" "$codex_orch" \
  "cd -P -- \"${TMP}/par/wt two\" && gh -R o/n pr merge 3" 2 1
expect_rc repo-orch-main "$TMP/primary" "$codex_orch" \
  'gh -R o/n pr merge 3' 0 0
expect_rc api-orch-main "$TMP/primary" "$codex_orch" \
  'gh api -X PUT repos/o/n/pulls/3/merge' 0 0
expect_rc api-explicit-get "$TMP/wt" "$claude_env" \
  'gh api "repos/o/n/pulls/3/merge" -X GET -f note=PUT' 0 0
expect_rc api-implicit-get "$TMP/wt" "$claude_env" \
  'gh api repos/o/n/pulls/3/merge' 0 0
expect_rc api-other-put "$TMP/wt" "$claude_env" \
  'gh api --method PUT repos/o/n/pulls/3/update-branch' 0 0
expect_rc api-quoted-mention "$TMP/wt" "$claude_env" \
  'printf "%s\n" "gh api -X PUT repos/o/n/pulls/3/merge"' 0 0

echo "pass=$PASS fail=$FAIL"
[[ $FAIL -eq 0 ]]
