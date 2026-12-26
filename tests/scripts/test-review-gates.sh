#!/usr/bin/env bash
# Review and state gates: an open pull request, test evidence, QA, and bounded fix loops.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

HEAD="0123456789abcdef0123456789abcdef01234567"
BASE="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA2="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SHA3="cccccccccccccccccccccccccccccccccccccccc"
export GH_LOG="$TMP/gh.log"
export GH_HEAD_SHA="$HEAD"
export GH_BASE_SHA="$BASE"
export GH_PR_STATE="open"
export GH_PR_BODY=""
export GH_PR_LIST="$TMP/prs.json"
export GH_CHECKS="$TMP/checks.json"
export GH_FILES="$TMP/files.json"
export GH_COMMENTS="$TMP/comments.json"
export GH_BASE_FILE="$TMP/base-content.txt"
export GH_HEAD_FILE="$TMP/head-content.txt"
export GH_COMMENT="$TMP/pr-comment.md"
export GH_ISSUE_COMMENT="$TMP/issue-comment.md"

cat >"$TMP/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_LOG:?}"
all="$*"
if [[ "$1" == "pr" && "$2" == "list" ]]; then
  cat "${GH_PR_LIST:?}"
  exit 0
fi
if [[ "$1" == "pr" && "$2" == "diff" ]]; then
  printf '%s\n' "diff --git a/README.md b/README.md" "diff --git a/dist/out.js b/dist/out.js" \
    "@@ -0,0 +1 @@" "+generated payload"
  exit 0
fi
if [[ "$1" == "pr" && "$2" == "view" ]]; then
  if [[ "$all" == *"--json body,title,baseRefOid"* ]]; then
    printf '%s\n' "${GH_BASE_SHA:?}"
  fi
  if [[ "$all" == *"--json body,title"* ]]; then
    printf '# PR: demo\n\n%s\n' "${GH_PR_BODY:-}"
    exit 0
  fi
  if [[ "$all" == *"-q .body"* || "$all" == *"--json body"* ]]; then
    printf '%s\n' "${GH_PR_BODY:-}"
    exit 0
  fi
  if [[ "$all" == *"headRefOid,state"* ]]; then
    printf '{"headRefOid":"%s","state":"%s"}\n' "${GH_HEAD_SHA:?}" "${GH_PR_STATE:-open}"
    exit 0
  fi
  if [[ "$all" == *"-q .baseRefOid"* ]]; then
    printf '%s\n' "${GH_BASE_SHA:?}"
    exit 0
  fi
  if [[ "$all" == *"-q .headRefOid"* ]]; then
    printf '%s\n' "${GH_HEAD_SHA:?}"
    exit 0
  fi
  printf '%s\n' "${GH_HEAD_SHA:?}"
  exit 0
fi
if [[ "$1" == "pr" && "$2" == "comment" ]]; then
  prev=""
  for arg in "$@"; do
    if [[ "$prev" == "--body-file" ]]; then
      cp "$arg" "${GH_COMMENT:?}"
      jq --slurpfile b <(jq -Rs '{body:.}' "$arg") '. + $b' "${GH_COMMENTS:?}" >"$GH_COMMENTS.tmp"
      mv "$GH_COMMENTS.tmp" "$GH_COMMENTS"
    fi
    prev="$arg"
  done
  exit 0
fi
if [[ "$1" == "issue" && "$2" == "comment" ]]; then
  prev=""
  for arg in "$@"; do
    if [[ "$prev" == "--body-file" ]]; then
      cp "$arg" "${GH_ISSUE_COMMENT:?}"
    fi
    prev="$arg"
  done
  exit 0
fi
if [[ "$1" == "issue" && "$2" == "view" ]]; then
  printf '%s\n' "# Demo"
  printf '%s\n' ""
  printf '%s\n' "Acceptance criteria: ship the change."
  exit 0
fi
if [[ "$1" == "issue" && "$2" == "edit" ]]; then
  exit 0
fi
if [[ "$1" == "api" ]]; then
  if [[ "$all" == *"check-runs"* ]]; then
    cat "${GH_CHECKS:?}"
    exit 0
  fi
  if [[ "$all" == *"/files"* ]]; then
    cat "${GH_FILES:?}"
    exit 0
  fi
  if [[ "$all" == *"/comments"* ]]; then
    cat "${GH_COMMENTS:?}"
    exit 0
  fi
  if [[ "$all" == *"/contents/"* ]]; then
    if [[ "$all" == *"ref=${GH_BASE_SHA}"* ]]; then
      if [[ ! -s "${GH_BASE_FILE}" ]]; then
        echo "404 Not Found" >&2
        exit 1
      fi
      cat "$GH_BASE_FILE"
      exit 0
    fi
    if [[ ! -s "${GH_HEAD_FILE}" ]]; then
      echo "404 Not Found" >&2
      exit 1
    fi
    cat "$GH_HEAD_FILE"
    exit 0
  fi
  if [[ "$all" == *"-X"* ]]; then
    exit 0
  fi
  printf '%s\n' '["state:in-progress"]'
  exit 0
fi
echo "unexpected gh: $*" >&2
exit 99
EOF
chmod +x "$TMP/gh"

reset_gh() {
  : >"$GH_LOG"
  rm -f "$GH_COMMENT" "$GH_ISSUE_COMMENT"
  printf '%s\n' '[]' >"$GH_PR_LIST"
  printf '%s\n' '{"check_runs":[]}' >"$GH_CHECKS"
  printf '%s\n' '[]' >"$GH_FILES"
  printf '%s\n' '[]' >"$GH_COMMENTS"
  : >"$GH_BASE_FILE"
  : >"$GH_HEAD_FILE"
  export GH_HEAD_SHA="$HEAD"
  export GH_PR_BODY=""
  export GH_PR_STATE="open"
}

pass_checks() {
  printf '{"check_runs":[{"name":"test","status":"completed","conclusion":"success","head_sha":"%s"}]}\n' "$GH_HEAD_SHA" >"$GH_CHECKS"
}

run_state() {
  PATH="$TMP:$PATH" "$ROOT/core/scripts/set-state.sh" --repo o/r --issue 7 --state "$1" >"$TMP/out" 2>"$TMP/err"
  rc=$?
  log="$(cat "$GH_LOG")"
  err="$(cat "$TMP/err")"
  out="$(cat "$TMP/out")"
}

run_verdict() {
  PATH="$TMP:$PATH" "$ROOT/core/scripts/apply-review-verdict.sh" \
    --repo o/r --issue 7 --pr 7 --verdict "$1" --workdir "$TMP/work" >"$TMP/out" 2>"$TMP/err"
  rc=$?
  log="$(cat "$GH_LOG")"
  err="$(cat "$TMP/err")"
  out="$(cat "$TMP/out")"
}

# --- state:review needs an open pull request that closes the issue ---
reset_gh
run_state review
if [[ "$rc" -ne 0 && "$err" == *"no open pull request that closes #7"* && "$log" == *"pr list"* && "$log" != *"-X PATCH"* ]]; then
  ok
else
  bad "review without a pull request rc=$rc err=$err log=$log"
fi

reset_gh
printf '%s\n' '[{"number":3,"state":"closed","headRefOid":"'"$HEAD"'","body":"Closes #7"}]' >"$GH_PR_LIST"
run_state review
if [[ "$rc" -ne 0 && "$err" == *"no open pull request"* && "$log" != *"-X PATCH"* ]]; then
  ok
else
  bad "closed pull request must not count rc=$rc err=$err"
fi

reset_gh
printf '%s\n' '[{"number":3,"state":"OPEN","headRefOid":"'"$HEAD"'","body":"See #7"}]' >"$GH_PR_LIST"
run_state review
if [[ "$rc" -ne 0 && "$log" != *"-X PATCH"* ]]; then
  ok
else
  bad "a mention is not a closing pull request rc=$rc err=$err"
fi

reset_gh
printf '%s\n' '[{"number":3,"state":"OPEN","headRefOid":"'"$HEAD"'","body":"Closes #70"}]' >"$GH_PR_LIST"
run_state review
if [[ "$rc" -ne 0 && "$log" != *"-X PATCH"* ]]; then
  ok
else
  bad "Closes #70 must not satisfy issue 7 rc=$rc err=$err"
fi

reset_gh
printf '%s\n' '[{"number":3,"state":"OPEN","headRefOid":"'"$HEAD"'","body":"Closes #7"}]' >"$GH_PR_LIST"
run_state review
if [[ "$rc" -eq 0 && "$out" == *"state:review"* && "$log" == *"-X PATCH"* ]]; then
  ok
else
  bad "open closing pull request should allow review rc=$rc out=$out err=$err log=$log"
fi

reset_gh
run_state in-progress
if [[ "$rc" -eq 0 && "$log" != *"pr list"* && "$log" == *"-X PATCH"* ]]; then
  ok
else
  bad "in-progress does not need a pull request rc=$rc log=$log err=$err"
fi

# --- approved needs a passing test run on this head ---
reset_gh
pass_checks
printf '%s\n' '[{"filename":"src/app.py","status":"modified"}]' >"$GH_FILES"
run_verdict approved
body="$(cat "$GH_COMMENT" 2>/dev/null || true)"
if [[ "$rc" -eq 0 && "$log" == *"review:approved"* && "$body" == *"sha=\"${HEAD}\""* ]]; then
  ok
else
  bad "passing tests should allow approval rc=$rc err=$err log=$log"
fi

reset_gh
printf '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure","head_sha":"%s"}]}\n' "$HEAD" >"$GH_CHECKS"
printf '%s\n' '[{"filename":"src/app.py","status":"modified"}]' >"$GH_FILES"
run_verdict approved
if [[ "$rc" -ne 0 && "$err" == *"review_tests_failed"* && "$log" != *"pr comment"* && "$log" != *"review:approved"* ]]; then
  ok
else
  bad "failed tests must refuse approval rc=$rc err=$err log=$log"
fi

reset_gh
printf '%s\n' '{"check_runs":[{"name":"lint","status":"completed","conclusion":"success","head_sha":"'"$HEAD"'"}]}' >"$GH_CHECKS"
run_verdict approved
if [[ "$rc" -ne 0 && "$err" == *"review_tests_missing"* && "$log" != *"pr comment"* ]]; then
  ok
else
  bad "a lint check is not a test run rc=$rc err=$err log=$log"
fi

reset_gh
printf '%s\n' '{"check_runs":[]}' >"$GH_CHECKS"
run_verdict approved
if [[ "$rc" -ne 0 && "$err" == *"review_tests_missing"* && "$log" != *"review:approved"* ]]; then
  ok
else
  bad "tests that did not run must refuse approval rc=$rc err=$err log=$log"
fi

reset_gh
pass_checks
printf '%s\n' '[{"filename":"conftest.py","status":"modified"}]' >"$GH_FILES"
run_verdict approved
if [[ "$rc" -ne 0 && "$err" == *"review_test_config_changed"* && "$err" == *"conftest.py"* && "$log" != *"pr comment"* ]]; then
  ok
else
  bad "conftest change must refuse approval rc=$rc err=$err log=$log"
fi

reset_gh
pass_checks
printf '%s\n' '[{"filename":"tests/test_app.py","status":"removed"}]' >"$GH_FILES"
run_verdict approved
if [[ "$rc" -ne 0 && "$err" == *"review_test_config_changed"* && "$err" == *"deletes this test file"* ]]; then
  ok
else
  bad "deleted test file must refuse approval rc=$rc err=$err log=$log"
fi

reset_gh
pass_checks
printf '%s\n' '[{"filename":"package.json","status":"modified"}]' >"$GH_FILES"
printf '%s\n' '{"name":"demo","version":"1.0.0","scripts":{"test":"vitest"}}' >"$GH_BASE_FILE"
printf '%s\n' '{"name":"demo","version":"1.0.1","scripts":{"test":"true"}}' >"$GH_HEAD_FILE"
run_verdict approved
if [[ "$rc" -ne 0 && "$err" == *"review_test_config_changed"* && "$err" == *"package.json"* ]]; then
  ok
else
  bad "changed test script must refuse approval rc=$rc err=$err log=$log"
fi

reset_gh
pass_checks
printf '%s\n' '[{"filename":"package.json","status":"modified"}]' >"$GH_FILES"
printf '%s\n' '{"name":"demo","version":"1.0.0","scripts":{"test":"vitest"}}' >"$GH_BASE_FILE"
printf '%s\n' '{"name":"demo","version":"1.0.1","scripts":{"test":"vitest"}}' >"$GH_HEAD_FILE"
run_verdict approved
if [[ "$rc" -eq 0 && "$log" == *"review:approved"* ]]; then
  ok
else
  bad "package.json version bump with the same test script is safe rc=$rc err=$err log=$log"
fi

# --- QA runs and passes before review when the QA layer is on ---
mkdir -p "$TMP/work/.relentless"
printf '%s\n' '{"layers":{"qa":true}}' >"$TMP/work/.relentless/config.json"
reset_gh
export GH_PR_BODY=$'## Summary\nhello\n\n## QA / dogfood result\npending\n'
out="$(PATH="$TMP:$PATH" "$ROOT/core/scripts/run-isolated-review.sh" \
  --repo o/r --pr 7 --issue 7 --workdir "$TMP/work" --harness claude --dry-run 2>"$TMP/err")"
rc=$?
err="$(cat "$TMP/err")"
if [[ "$rc" -ne 0 && "$err" == *"qa_required"* && "$err" == *"pending"* && "$out" != *"would spawn"* && "$out" != *"foreground: reviewer"* ]]; then
  ok
else
  bad "pending QA must block the reviewer rc=$rc out=$out err=$err"
fi

reset_gh
export GH_PR_BODY=$'## Summary\nhello\n\n## QA / dogfood result\nStatus: fail\n'
PATH="$TMP:$PATH" "$ROOT/core/scripts/apply-review-verdict.sh" \
  --repo o/r --issue 7 --pr 7 --verdict approved --workdir "$TMP/work" >"$TMP/out" 2>"$TMP/err"
rc=$?
err="$(cat "$TMP/err")"
log="$(cat "$GH_LOG")"
if [[ "$rc" -ne 0 && "$err" == *"qa_required"* && "$err" == *"failing"* && "$log" != *"review:approved"* ]]; then
  ok
else
  bad "failing QA must block approval rc=$rc err=$err log=$log"
fi

reset_gh
# The checkout passed with --workdir holds the base commit, even when the
# orchestrator runs from another repo. The prompt must use its filtered diff.
git -C "$TMP/work" init -q -b main
printf '%s\n' 'dist/*.js linguist-generated' >"$TMP/work/.gitattributes"
git -C "$TMP/work" add .gitattributes
git -C "$TMP/work" -c user.name=Test -c user.email=t@example.com commit -qm attributes
export GH_BASE_SHA="$(git -C "$TMP/work" rev-parse HEAD)"
export GH_PR_BODY=$'## Summary\nhello\n\n## QA / dogfood result\nStatus: pass\nexercised the login\n'
out="$(PATH="$TMP:$PATH" "$ROOT/core/scripts/run-isolated-review.sh" \
  --repo o/r --pr 7 --issue 7 --workdir "$TMP/work" --harness claude --dry-run 2>"$TMP/err")"
rc=$?
err="$(cat "$TMP/err")"
if [[ "$rc" -eq 0 && "$out" == *"would spawn"* && "$out" == *"foreground: reviewer"* ]]; then
  ok
else
  bad "passing QA should let the reviewer start rc=$rc out=$out err=$err"
fi

prompt="$TMP/work/.relentless/review/7/reviewer-prompt.md"
if grep -Fq 'skipped (generated): dist/out.js' "$prompt" && grep -Fq 'exercised the login' "$prompt" \
  && grep -Fq 'diff --git a/README.md b/README.md' "$prompt" && ! grep -Fq 'generated payload' "$prompt"; then
  ok
else
  bad "review prompt should pass QA and source changes through and summarize generated changes from --workdir"
fi
export GH_BASE_SHA="$BASE"

# QA off: a missing section does not block (covered by the approval case above, workdir has qa on now).
rm -rf "$TMP/work/.relentless"

# --- changes_requested rounds, then a decision ---
reset_gh
pass_checks
export GH_HEAD_SHA="$HEAD"
run_verdict changes_requested
if [[ "$rc" -eq 0 && "$out" == *"round 1 of 2"* && "$log" == *"state:in-progress"* && ! -s "$GH_ISSUE_COMMENT" ]]; then
  ok
else
  bad "first changes_requested round should resume rc=$rc out=$out err=$err"
fi

reset_gh
# Keep the comment the first call stored, then use a new head.
# reset_gh clears comments, so replay the first marker and add the second head.
cat >"$GH_COMMENTS" <<EOF
[{"body":"🤖 changes_requested — back to state:in-progress\n\n<!-- relentless:author=agent -->\n<!-- relentless:review-verdict verdict=\"changes_requested\" sha=\"${HEAD}\" -->\n"}]
EOF
export GH_HEAD_SHA="$SHA2"
run_verdict changes_requested
if [[ "$rc" -eq 0 && "$out" == *"round 2 of 2"* && "$log" == *"state:in-progress"* ]]; then
  ok
else
  bad "second changes_requested round should resume rc=$rc out=$out err=$err log=$log"
fi

reset_gh
cat >"$GH_COMMENTS" <<EOF
[
  {"body":"🤖 changes_requested — back to state:in-progress\n\n<!-- relentless:author=agent -->\n<!-- relentless:review-verdict verdict=\"changes_requested\" sha=\"${HEAD}\" -->\n"},
  {"body":"🤖 changes_requested — back to state:in-progress\n\n<!-- relentless:author=agent -->\n<!-- relentless:review-verdict verdict=\"changes_requested\" sha=\"${SHA2}\" -->\n"}
]
EOF
export GH_HEAD_SHA="$SHA3"
run_verdict changes_requested
issue="$(cat "$GH_ISSUE_COMMENT" 2>/dev/null || true)"
if [[ "$rc" -ne 0 && "$err" == *"changes_requested limit reached (3 of 2)"* && "$issue" == *"relentless:decision-request"* && "$issue" == *"### 1."* && "$log" == *"human:pending"* && "$log" == *"state:blocked"* && "$log" != *"state:in-progress"* ]]; then
  ok
else
  bad "third changes_requested round must ask for a decision rc=$rc err=$err issue=$issue log=$log"
fi

# --- CI fix passes, then a decision ---
run_ci() {
  PATH="$TMP:$PATH" "$ROOT/core/scripts/record-ci-fix-pass.sh" --repo o/r --pr 7 --issue 7 >"$TMP/out" 2>"$TMP/err"
  rc=$?
  log="$(cat "$GH_LOG")"
  err="$(cat "$TMP/err")"
  out="$(cat "$TMP/out")"
}

reset_gh
export GH_HEAD_SHA="$HEAD"
printf '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure","head_sha":"%s"}]}\n' "$HEAD" >"$GH_CHECKS"
run_ci
marker="$(cat "$GH_COMMENT" 2>/dev/null || true)"
if [[ "$rc" -eq 0 && "$out" == *"1 of 3"* && "$marker" == *"relentless:ci-fix-pass"* && "$marker" == *"sha=\"${HEAD}\""* && ! -s "$GH_ISSUE_COMMENT" ]]; then
  ok
else
  bad "first CI fix pass should be recorded rc=$rc out=$out err=$err marker=$marker"
fi

reset_gh
export GH_HEAD_SHA="$HEAD"
printf '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure","head_sha":"%s"}]}\n' "$HEAD" >"$GH_CHECKS"
cat >"$GH_COMMENTS" <<EOF
[{"body":"🤖 CI failed — one fix pass on the same branch\n\n<!-- relentless:author=agent -->\n<!-- relentless:ci-fix-pass sha=\"${HEAD}\" checks=\"test\" -->\n"}]
EOF
run_ci
issue="$(cat "$GH_ISSUE_COMMENT" 2>/dev/null || true)"
if [[ "$rc" -ne 0 && "$err" == *"same checks failed again"* && "$issue" == *"relentless:decision-request"* && "$log" != *"pr comment"* ]]; then
  ok
else
  bad "a repeated CI failure must ask for a decision rc=$rc err=$err issue=$issue log=$log"
fi

reset_gh
export GH_HEAD_SHA="$HEAD"
printf '{"check_runs":[{"name":"beta","status":"completed","conclusion":"failure","head_sha":"%s"}]}\n' "$HEAD" >"$GH_CHECKS"
{
  printf '%s\n' '['
  i=1
  while [[ "$i" -le 3 ]]; do
    [[ "$i" -gt 1 ]] && printf '%s\n' ','
    printf '%s\n' '{"body":"🤖 CI failed — one fix pass on the same branch\n\n<!-- relentless:author=agent -->\n<!-- relentless:ci-fix-pass sha=\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'"$i"'\" checks=\"alpha'"$i"'\" -->\n"}'
    i=$((i + 1))
  done
  printf '%s\n' ']'
} >"$GH_COMMENTS"
run_ci
issue="$(cat "$GH_ISSUE_COMMENT" 2>/dev/null || true)"
if [[ "$rc" -ne 0 && "$err" == *"already had 3 CI fix passes"* && "$issue" == *"relentless:decision-request"* && "$log" == *"state:blocked"* && "$log" != *"pr comment"* ]]; then
  ok
else
  bad "CI fix pass cap must ask for a decision rc=$rc err=$err issue=$issue log=$log"
fi

reset_gh
printf '{"check_runs":[{"name":"test","status":"in_progress","conclusion":null,"head_sha":"%s"}]}\n' "$HEAD" >"$GH_CHECKS"
run_ci
if [[ "$rc" -eq 3 && "$err" == *"still running"* && ! -s "$GH_ISSUE_COMMENT" && "$log" != *"pr comment"* ]]; then
  ok
else
  bad "pending CI must wait rc=$rc err=$err log=$log"
fi

echo "pass=$PASS fail=$FAIL"
[[ $FAIL -eq 0 ]]
