#!/usr/bin/env bash
# Decision request dedupe, manual-work refusal, and answered human:pending cleanup.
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
    */comments*)
      printf '%s\n' "${GH_COMMENTS_JSON:-[]}"
      exit 0
      ;;
    */events*)
      printf '%s\n' "${GH_EVENTS_JSON:-[]}"
      exit 0
      ;;
    *"-X PATCH"*)
      echo '{"html_url":"https://github.com/o/n/issues/1"}'
      exit 0
      ;;
    *"--jq"*)
      jq_expr=""
      prev=""
      for arg in "$@"; do
        if [[ "$prev" == "--jq" ]]; then
          jq_expr="$arg"
          break
        fi
        prev="$arg"
      done
      raw="${GH_ISSUE_JSON:-}"
      [[ -n "$raw" ]] || raw='{"labels":[]}'
      jq -r "$jq_expr" <<<"$raw"
      exit 0
      ;;
    *)
      raw="${GH_ISSUE_JSON:-}"
      [[ -n "$raw" ]] || raw='{"labels":[]}'
      printf '%s\n' "$raw"
      exit 0
      ;;
  esac
fi
if [[ "$1" == "issue" && "$2" == "comment" ]]; then
  echo "https://github.com/o/n/issues/1#issuecomment-999"
  exit 0
fi
if [[ "$1" == "issue" && "$2" == "edit" ]]; then
  exit 0
fi
exit 0
EOF
chmod +x "$BIN/gh"
export PATH="$BIN:$PATH"

VALID_BODY="$TMP/valid.md"
cat >"$VALID_BODY" <<'EOF'
🤖 Decision needed

<!-- relentless:author=agent -->
<!-- relentless:decision-request -->

## Question
Which storage engine should the agent implement?

## Options

### 1. Implement SQLite storage
- **Changes:** agent adds SQLite adapter and tests.

### 2. Close the issue
- **Changes:** agent closes the issue without code changes.

## Recommendation
**Option 1** — simplest local fit.
EOF

MANUAL_OPT_BODY="$TMP/manual-opt.md"
cat >"$MANUAL_OPT_BODY" <<'EOF'
🤖 Decision needed

<!-- relentless:author=agent -->
<!-- relentless:decision-request -->

## Question
How should we resolve the PR conflict?

## Options

### 1. Merge the pull request manually
- **Changes:** human resolves conflicts locally and pushes.

### 2. Close the issue
- **Changes:** agent closes the issue.

## Recommendation
**Option 2** — stop work.
EOF

MANUAL_REC_BODY="$TMP/manual-rec.md"
cat >"$MANUAL_REC_BODY" <<'EOF'
🤖 Decision needed

<!-- relentless:author=agent -->
<!-- relentless:decision-request -->

## Question
How to proceed?

## Options

### 1. Retry on a fresh branch
- **Changes:** agent opens a fresh branch.

## Recommendation
Have the human fix the branch and push.
EOF

PREREQ_BODY="$TMP/prereq.md"
cat >"$PREREQ_BODY" <<'EOF'
🤖 Decision needed

<!-- relentless:author=agent -->
<!-- relentless:decision-request -->

## Question
Token lacks write permission. How should we proceed?

## Options

### 1. The human updates the token permissions, then the agent retries
- **Changes:** once permissions are updated, the agent retries the run.

### 2. Close the issue
- **Changes:** stop the work.

## Recommendation
**Option 1** — unblocks the automated run.
EOF

# 1. Valid request posts comment and applies labels
export GH_LOG="$TMP/log1.txt"; : >"$GH_LOG"
export GH_ISSUE_JSON='{"labels":[{"name":"state:in-progress"}]}'
export GH_COMMENTS_JSON='[]'
export GH_EVENTS_JSON='[]'
out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$VALID_BODY" 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q '^issue comment 1 --repo o/n' "$GH_LOG" && grep -q 'add-label human:pending' "$GH_LOG"; then
  ok
else
  bad "valid request should post comment and add human:pending (rc=$rc out=$out)"
fi

# 2. Second request while first is still unanswered posts nothing new
export GH_LOG="$TMP/log2.txt"; : >"$GH_LOG"
export GH_ISSUE_JSON='{"labels":[{"name":"human:pending"},{"name":"state:blocked"}]}'
export GH_COMMENTS_JSON='[{"id":42,"created_at":"2026-12-17T10:00:00Z","body":"<!-- relentless:decision-request -->\nOld request"}]'
export GH_EVENTS_JSON='[]'
out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$VALID_BODY" 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q 'reused=true' <<<"$out" && ! grep -q '^issue comment' "$GH_LOG" && ! grep -q '^issue edit' "$GH_LOG"; then
  ok
else
  bad "unanswered request should be reused without posting (rc=$rc out=$out)"
fi

expect_reused() {
  local id="$1" out
  : >"$GH_LOG"
  if out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$VALID_BODY" 2>&1)" \
      && [[ "$out" == *"reused=true, comment_id=$id)"* ]] \
      && grep -q -- '--paginate .*comments' "$GH_LOG" && grep -q -- '--paginate .*events' "$GH_LOG" \
      && ! grep -Eq '^issue | -X PATCH' "$GH_LOG"; then
    ok
  else
    bad "expected reuse of #$id without writes ($out)"
  fi
}

# Board discussion is context only, even if the text mentions the request marker or an option.
GH_COMMENTS_JSON+=$'\n'
GH_COMMENTS_JSON+='[{"id":43,"created_at":"2026-12-17T10:03:00Z","body":"☺️ **Comentário**\n\nOption 1 needs context on relentless:decision-request.\n\n<!-- relentless:author=human decider=\"ada\" -->\n<!-- relentless:discussion -->"}]'
expect_reused 42
GH_COMMENTS_JSON="${GH_COMMENTS_JSON/relentless:decision-request./the timeline.}"
expect_reused 42

# The answer is saved, but its label change has not completed. The current
# pending event is on page two and the original request was the issue body.
GH_COMMENTS_JSON='[{"id":44,"author_association":"OWNER","created_at":"2026-12-17T10:04:00Z","body":"☺️ **Decisão**\n\nContinue.\n\n<!-- relentless:author=human decider=\"Ada\" -->\n<!-- relentless:decision option=\"custom\" -->\n<!-- board:pending=123 -->"}]'
GH_EVENTS_JSON='[{"id":120,"event":"labeled","label":{"name":"human:decided"}}]
[{"id":123,"event":"labeled","label":{"name":"human:pending"}}]'
expect_reused 44

# An answer for a prior pending event cannot suppress a different request.
GH_EVENTS_JSON="${GH_EVENTS_JSON/123/124}"
: >"$GH_LOG"
if out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$VALID_BODY" 2>&1)" \
    && grep -q '^issue comment 1 --repo o/n' "$GH_LOG"; then
  ok
else
  bad "a previous board answer hid a new request ($out)"
fi

# Incomplete history must not cause an extra request.
GH_EVENTS_JSON='[] {"message":"page unavailable"}'
: >"$GH_LOG"
if ! out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$VALID_BODY" 2>&1)" \
    && ! grep -Eq '^issue | -X PATCH' "$GH_LOG"; then
  ok
else
  bad "unverified decision history should stop before any writes ($out)"
fi

# 3. After human replies with a comment, a new request IS posted
export GH_LOG="$TMP/log3.txt"; : >"$GH_LOG"
export GH_ISSUE_JSON='{"labels":[{"name":"human:pending"},{"name":"state:blocked"}]}'
export GH_COMMENTS_JSON='[{"id":42,"created_at":"2026-12-17T10:00:00Z","body":"<!-- relentless:decision-request -->\nOld request"},{"id":43,"created_at":"2026-12-17T10:05:00Z","body":"Option 1 please"}]'
export GH_EVENTS_JSON='[]'
out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$VALID_BODY" 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q '^issue comment 1 --repo o/n' "$GH_LOG"; then
  ok
else
  bad "request after human reply should post (rc=$rc out=$out)"
fi

# A new request after a decision starts a fresh cycle, with one gate label.
export GH_ISSUE_JSON='{"labels":[{"name":"human:decided"},{"name":"state:todo"}]}'
: >"$GH_LOG"
if out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$VALID_BODY" 2>&1)" \
    && grep -q -- '--add-label human:pending --remove-label human:decided' "$GH_LOG"; then
  ok
else
  bad "a new request kept the previous decision label ($out)"
fi

# 4. Option delegating manual work is refused and writes nothing
export GH_LOG="$TMP/log4.txt"; : >"$GH_LOG"
out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$MANUAL_OPT_BODY" 2>&1)"
rc=$?
if [[ "$rc" -ne 0 ]] && grep -q 'option_delegates_manual_work' <<<"$out" && [[ ! -s "$GH_LOG" ]]; then
  ok
else
  bad "manual-work option should be refused with no gh calls (rc=$rc out=$out)"
fi

# 5. Recommendation delegating manual work is refused and writes nothing
export GH_LOG="$TMP/log5.txt"; : >"$GH_LOG"
out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$MANUAL_REC_BODY" 2>&1)"
rc=$?
if [[ "$rc" -ne 0 ]] && grep -q 'option_delegates_manual_work' <<<"$out" && [[ ! -s "$GH_LOG" ]]; then
  ok
else
  bad "manual-work recommendation should be refused with no gh calls (rc=$rc out=$out)"
fi

# 6. External prerequisite followed by "then the agent retries" is allowed
export GH_LOG="$TMP/log6.txt"; : >"$GH_LOG"
export GH_ISSUE_JSON='{"labels":[{"name":"state:in-progress"}]}'
export GH_COMMENTS_JSON='[]'
export GH_EVENTS_JSON='[]'
out="$(bash "$ROOT/core/scripts/request-decision.sh" --repo o/n --issue 1 --body-file "$PREREQ_BODY" 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q '^issue comment 1 --repo o/n' "$GH_LOG"; then
  ok
else
  bad "external prerequisite option should be allowed (rc=$rc out=$out)"
fi

# 7. clear-answered-pending removes human:pending when human:decided is newer
export GH_LOG="$TMP/log7.txt"; : >"$GH_LOG"
export GH_ISSUE_JSON='{"labels":[{"name":"human:pending"},{"name":"human:decided"}]}'
export GH_EVENTS_JSON='[{"event":"labeled","label":{"name":"human:pending"},"created_at":"2026-12-17T10:00:00Z"},{"event":"labeled","label":{"name":"human:decided"},"created_at":"2026-12-17T10:05:00Z"}]'
out="$(bash "$ROOT/core/scripts/clear-answered-pending.sh" --repo o/n --issue 1 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q 'cleared=true' <<<"$out" && grep -q -- '--remove-label human:pending' "$GH_LOG" && ! grep -q 'human:decided' "$GH_LOG"; then
  ok
else
  bad "answered human:pending older than human:decided should be removed (rc=$rc out=$out)"
fi

# 8. clear-answered-pending keeps human:pending when it is newer than human:decided
export GH_LOG="$TMP/log8.txt"; : >"$GH_LOG"
export GH_ISSUE_JSON='{"labels":[{"name":"human:pending"},{"name":"human:decided"}]}'
export GH_EVENTS_JSON='[{"event":"labeled","label":{"name":"human:decided"},"created_at":"2026-12-17T10:00:00Z"},{"event":"labeled","label":{"name":"human:pending"},"created_at":"2026-12-17T10:05:00Z"}]'
out="$(bash "$ROOT/core/scripts/clear-answered-pending.sh" --repo o/n --issue 1 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q 'cleared=false' <<<"$out" && ! grep -q '^issue edit' "$GH_LOG"; then
  ok
else
  bad "human:pending newer than human:decided must be kept (rc=$rc out=$out)"
fi

# 9. clear-answered-pending never removes human:pending without human:decided
export GH_LOG="$TMP/log9.txt"; : >"$GH_LOG"
export GH_ISSUE_JSON='{"labels":[{"name":"human:pending"}]}'
export GH_EVENTS_JSON='[{"event":"labeled","label":{"name":"human:pending"},"created_at":"2026-12-17T10:00:00Z"}]'
out="$(bash "$ROOT/core/scripts/clear-answered-pending.sh" --repo o/n --issue 1 2>&1)"
rc=$?
if [[ "$rc" -eq 0 ]] && grep -q 'cleared=false' <<<"$out" && ! grep -q '^issue edit' "$GH_LOG"; then
  ok
else
  bad "human:pending without human:decided must never be removed (rc=$rc out=$out)"
fi

printf 'decisions: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
