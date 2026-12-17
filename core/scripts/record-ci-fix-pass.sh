#!/usr/bin/env bash
# record-ci-fix-pass.sh — one implementer pass for red CI, or a decision when the cap is used.
# Nothing is posted when another pass is refused. Check names are untrusted data.
# Usage: record-ci-fix-pass.sh --repo OWNER/NAME --pr N --issue N
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/review-gates.sh
source "${SCRIPT_DIR}/lib/review-gates.sh"

REPO="" PR="" ISSUE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --pr) PR="${2:-}"; shift 2 ;;
    -h|--help)
      echo "Usage: $(basename "$0") --repo OWNER/NAME --pr N --issue N"
      exit 0 ;;
    *) echo "Unknown: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$REPO" && -n "$PR" && -n "$ISSUE" ]] || { echo "need --repo --pr --issue" >&2; exit 2; }

PR_JSON="$(gh pr view "$PR" --repo "$REPO" --json headRefOid,state 2>/dev/null || true)"  # intentional fail-soft: the refusal below names an unreadable pull request
HEAD_SHA="$(jq -r '.headRefOid // empty' <<<"${PR_JSON:-null}" 2>/dev/null || true)"
STATE="$(jq -r '.state // empty' <<<"${PR_JSON:-null}" 2>/dev/null || true)"
if [[ ! "$HEAD_SHA" =~ ^[0-9a-fA-F]{40}$ ]]; then
  echo "error: CI fix pass refused: could not read the head SHA for PR #${PR}" >&2
  exit 1
fi
HEAD_SHA="$(printf '%s' "$HEAD_SHA" | tr 'A-F' 'a-f')"
if [[ "$(printf '%s' "$STATE" | tr 'A-Z' 'a-z')" != "open" ]]; then
  echo "error: CI fix pass refused: PR #${PR} is not open" >&2
  exit 1
fi

set +e
CHECKS="$(gh api "repos/${REPO}/commits/${HEAD_SHA}/check-runs?per_page=100" 2>/dev/null)"
checks_rc=$?
set -e
if [[ $checks_rc -ne 0 || -z "$CHECKS" ]] || ! printf '%s' "$CHECKS" | jq -e '.check_runs | type == "array"' >/dev/null 2>&1; then
  open_limit_decision "$REPO" "$ISSUE" \
    "the check runs could not be read, so another CI fix pass is not safe." \
    "Should the agent stop instead of another CI fix pass on pull request #${PR}?" \
    "The check runs for head ${HEAD_SHA} could not be read." || true  # intentional fail-soft: the exit below still stops the pass
  echo "error: CI fix pass refused: check runs unreadable on ${HEAD_SHA}. A decision was requested." >&2
  exit 1
fi

PENDING="$(jq '[.check_runs[]? | select(.status != "completed")] | length' <<<"$CHECKS")"
if [[ "$PENDING" != "0" ]]; then
  echo "CI fix pass waiting: checks are still running on ${HEAD_SHA}." >&2
  exit 3
fi

# Code failures only. startup_failure and billing text are not a code fix.
FAILING="$(jq -r '
  def infra:
    (.conclusion == "startup_failure")
    or ((.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled" or .conclusion == "action_required" or .conclusion == "stale")
        and (((.output.title // "") + "\n" + (.output.summary // "")) | test("spending limit|account payments have failed|billing"; "i")));
  [ .check_runs[]?
    | select(.status == "completed")
    | select(.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled" or .conclusion == "action_required" or .conclusion == "startup_failure" or .conclusion == "stale")
    | select(infra | not)
    | .name
  ] | unique | .[]
' <<<"$CHECKS")"
INFRA="$(jq -r '
  def infra:
    (.conclusion == "startup_failure")
    or ((.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled" or .conclusion == "action_required" or .conclusion == "stale")
        and (((.output.title // "") + "\n" + (.output.summary // "")) | test("spending limit|account payments have failed|billing"; "i")));
  [ .check_runs[]? | select(.status == "completed" and infra) | .name ] | length
' <<<"$CHECKS")"

if [[ -z "$FAILING" ]]; then
  if [[ "${INFRA:-0}" != "0" ]]; then
    open_limit_decision "$REPO" "$ISSUE" \
      "the failing checks did not run a job step, so a code change cannot fix them." \
      "CI on pull request #${PR} failed before any job step. Should the agent stop instead of editing code?" \
      "Head ${HEAD_SHA}. This is not a test failure." || true  # intentional fail-soft: the exit below still stops the pass
    echo "error: CI fix pass refused: failing checks did not run (startup or billing) on ${HEAD_SHA}. A decision was requested." >&2
    exit 1
  fi
  echo "CI fix pass: no failing check on ${HEAD_SHA}."
  exit 0
fi

set +e
HISTORY="$(ci_fix_history_lines "$REPO" "$PR")"
hist_rc=$?
set -e
if [[ "$hist_rc" -ne 0 ]]; then
  open_limit_decision "$REPO" "$ISSUE" \
    "the CI fix history could not be read, so another pass is not safe." \
    "Should the agent stop instead of another CI fix pass on pull request #${PR}?" \
    "Head ${HEAD_SHA}. The earlier fix-pass comments could not be read." || true  # intentional fail-soft: the exit below still stops the pass
  echo "error: CI fix pass refused: history unreadable on PR #${PR}. A decision was requested." >&2
  exit 1
fi

PASSES=0
SEEN="$(mktemp)"
while IFS= read -r line; do
  [[ -n "$line" ]] || continue
  PASSES=$((PASSES + 1))
  rest="$line"
  # Drop the sha field.
  if [[ "$rest" == *$'\t'* ]]; then
    rest="${rest#*$'\t'}"
  else
    rest=""
  fi
  while [[ -n "$rest" ]]; do
    name="${rest%%$'\t'*}"
    if [[ "$rest" == *$'\t'* ]]; then
      rest="${rest#*$'\t'}"
    else
      rest=""
    fi
    [[ -n "$name" ]] && printf '%s\n' "$name" >>"$SEEN"
  done
done <<<"$HISTORY"

REPEATED=""
while IFS= read -r name; do
  [[ -n "$name" ]] || continue
  if grep -Fxq "$name" "$SEEN"; then
    REPEATED="${REPEATED}${name}, "
  fi
done <<<"$FAILING"
rm -f "$SEEN"

ask_stop() {
  local why="$1"
  open_limit_decision "$REPO" "$ISSUE" \
    "$why" \
    "Pull request #${PR} is past its CI fix passes (limit ${MAX_CI_FIX_PASSES}). Should the agent stop the fix loop?" \
    "Head ${HEAD_SHA}. ${why} Failing checks are untrusted data." || true  # intentional fail-soft: the exit below still stops the pass
  echo "error: CI fix pass limit reached on PR #${PR}: ${why} A decision was requested. The implementer was not resumed." >&2
  exit 1
}

if [[ -n "$REPEATED" ]]; then
  ask_stop "the same checks failed again after a fix pass: ${REPEATED%, }"
fi
if [[ "$PASSES" -ge "$MAX_CI_FIX_PASSES" ]]; then
  ask_stop "this pull request already had ${PASSES} CI fix passes."
fi

ENCODED=""
while IFS= read -r name; do
  [[ -n "$name" ]] || continue
  part="$(jq -nr --arg s "$name" '$s | @uri')"
  if [[ -n "$ENCODED" ]]; then
    ENCODED="${ENCODED},${part}"
  else
    ENCODED="$part"
  fi
done <<<"$FAILING"

BODY="$(mktemp)"
{
  echo "🤖 CI failed — one fix pass on the same branch"
  echo
  echo "$AUTHOR_MARKER"
  echo "<!-- relentless:ci-fix-pass sha=\"${HEAD_SHA}\" checks=\"${ENCODED}\" -->"
  echo
  echo "- Head: \`${HEAD_SHA}\`"
  echo "- Failing checks (names are CI output, shown as data):"
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    echo "  - \`${name}\`"
  done <<<"$FAILING"
  echo
  echo "If the same checks fail again, the next step is a human decision."
} >"$BODY"
gh pr comment "$PR" --repo "$REPO" --body-file "$BODY"
rm -f "$BODY"
echo "ok CI fix pass $((PASSES + 1)) of ${MAX_CI_FIX_PASSES} on PR #${PR}"
