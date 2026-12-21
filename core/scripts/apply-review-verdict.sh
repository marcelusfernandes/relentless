#!/usr/bin/env bash
# apply-review-verdict.sh — after ISOLATED reviewer verdict, set labels.
# changes_requested → state:in-progress (implementer resumes).
# approved → review:approved + state:review (orchestrator then runs merge-if-ready).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/review-gates.sh
source "${SCRIPT_DIR}/lib/review-gates.sh"

REPO="" ISSUE="" PR="" VERDICT="" REVIEW_OUT="" WORKDIR="."
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --pr) PR="${2:-}"; shift 2 ;;
    --verdict) VERDICT="${2:-}"; shift 2 ;;
    --review-out) REVIEW_OUT="${2:-}"; shift 2 ;;
    --workdir) WORKDIR="${2:-}"; shift 2 ;;
    *) shift ;;
  esac
done
[[ -n "$REPO" && -n "$ISSUE" && -n "$VERDICT" ]] || { echo "need --repo --issue --verdict" >&2; exit 2; }

# Findings live in .relentless/review/<pr>/reviewer-out.md until this comment posts them.
if [[ -z "$REVIEW_OUT" && -n "$PR" ]]; then
  candidate="${WORKDIR}/.relentless/review/${PR}/reviewer-out.md"
  if [[ -f "$candidate" ]]; then
    REVIEW_OUT="$candidate"
  fi
fi

collect_findings() {
  local file="$1"
  [[ -n "$file" && -f "$file" ]] || return 0
  grep -i -E '\[(blocker|major|minor|nit)\]' "$file" || true  # intentional fail-soft: no tagged findings
}

# Full headRefOid of the PR that was reviewed. Merge compares this exact value.
HEAD_SHA=""
if [[ -n "$PR" ]]; then
  set +e
  # intentional: stderr is replaced by the refusal below when the head SHA cannot be read
  HEAD_SHA="$(gh pr view "$PR" --repo "$REPO" --json headRefOid -q .headRefOid 2>/dev/null)"
  rc=$?
  set -e
  HEAD_SHA="${HEAD_SHA//$'\r'/}"
  HEAD_SHA="${HEAD_SHA//$'\n'/}"
  if [[ $rc -ne 0 || ! "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]]; then
    echo "error: could not read the full head SHA for PR #${PR}; not recording a review verdict" >&2
    exit 1
  fi
fi

post_verdict_comment() {
  local title="$1" with_findings="${2:-0}" findings="" body_file="" rc=0
  [[ -n "$PR" ]] || return 0
  if [[ "$with_findings" -eq 1 ]]; then
    findings="$(collect_findings "$REVIEW_OUT")"
  fi
  body_file="$(mktemp)"
  {
    echo "$title"
    echo
    echo "<!-- relentless:author=agent -->"
    echo "<!-- relentless:review-verdict verdict=\"${VERDICT}\" sha=\"${HEAD_SHA}\" -->"
    if [[ -n "$findings" ]]; then
      echo
      echo "## Findings"
      printf '%s\n' "$findings"
    fi
  } >"$body_file"
  set +e
  gh pr comment "$PR" --repo "$REPO" --body-file "$body_file"
  rc=$?
  set -e
  rm -f "$body_file"
  return "$rc"
}

# The SHA lives in the comment. Labels change only after that comment is posted.
# A failed comment exits before any label write, so review:approved cannot exist without a SHA.
case "$VERDICT" in
  approved)
    require_qa_before_review "$REPO" "$PR" ""
    require_approval_evidence "$REPO" "$PR" "$HEAD_SHA"
    if ! post_verdict_comment "🤖 review:approved" 0; then
      echo "error: could not post the review verdict on PR #${PR}. review:approved was not applied." >&2
      exit 1
    fi
    gh api -X POST "repos/${REPO}/issues/${ISSUE}/labels" -f "labels[]=review:approved" >/dev/null || true  # intentional fail-soft: comment already holds the SHA
    set_issue_state "$REPO" "$ISSUE" "state:review" 1
    echo "ok approved → review:approved + state:review (next: merge-if-ready.sh)"
    ;;
  changes_requested)
    require_qa_before_review "$REPO" "$PR" ""
    set +e
    ROUNDS="$(changes_requested_count "$REPO" "$PR" "$HEAD_SHA" | tr -cd '0-9')"
    rounds_rc=$?
    set -e
    if [[ "$rounds_rc" -ne 0 ]]; then
      open_limit_decision "$REPO" "$ISSUE" \
        "the review history could not be read, so another fix pass is not safe." \
        "The review comments on pull request #${PR} could not be read. Should the agent stop instead of another fix pass?" \
        "Pull request #${PR}, head ${HEAD_SHA}. Another changes_requested pass was not started." || true  # intentional fail-soft: the refusal below still stops the pass
      echo "error: changes_requested limit: review comments unreadable on PR #${PR}. A decision was requested. The implementer was not resumed." >&2
      exit 1
    fi
    if [[ "$ROUNDS" -gt "$MAX_REVIEW_FIX_ROUNDS" ]]; then
      if ! post_verdict_comment "🤖 changes_requested — fix round limit reached" 1; then
        echo "error: could not post the review verdict on PR #${PR}. No labels were changed." >&2
        exit 1
      fi
      gh api -X DELETE "repos/${REPO}/issues/${ISSUE}/labels/review%3Aapproved" 2>/dev/null || true  # intentional fail-soft: label may already be absent
      open_limit_decision "$REPO" "$ISSUE" \
        "this pull request already used its changes_requested rounds." \
        "Pull request #${PR} has had ${ROUNDS} changes_requested rounds (limit ${MAX_REVIEW_FIX_ROUNDS}). Should the agent stop the fix loop?" \
        "Head ${HEAD_SHA}. Rounds are counted per head SHA. The implementer is not sent back."
      echo "error: changes_requested limit reached (${ROUNDS} of ${MAX_REVIEW_FIX_ROUNDS}) on PR #${PR}. A decision was requested. The implementer was not resumed." >&2
      exit 1
    fi
    if ! post_verdict_comment "🤖 changes_requested — back to state:in-progress" 1; then
      echo "error: could not post the review verdict on PR #${PR}. No labels were changed." >&2
      exit 1
    fi
    gh api -X DELETE "repos/${REPO}/issues/${ISSUE}/labels/review%3Aapproved" 2>/dev/null || true  # intentional fail-soft: label may already be absent
    set_issue_state "$REPO" "$ISSUE" "state:in-progress" 1
    echo "ok changes_requested → state:in-progress (round ${ROUNDS} of ${MAX_REVIEW_FIX_ROUNDS})"
    ;;
  *) echo "verdict must be approved|changes_requested" >&2; exit 2 ;;
esac
