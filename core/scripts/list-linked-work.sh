#!/usr/bin/env bash
# list-linked-work.sh — sub-issues, linked pull requests, and the recorded plan
# checklist for one issue. A resumed run reads this before creating more work.
#
# Usage: list-linked-work.sh --repo OWNER/NAME --issue N [--json]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/linked-work.sh
source "${SCRIPT_DIR}/lib/linked-work.sh"

REPO="" ISSUE="" AS_JSON=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME --issue N [--json]

Prints native sub-issues, pull requests linked to the issue (a closing keyword,
a <type>/<n>-<slug> branch, or a timeline cross-reference), and the checklist
from the latest <!-- relentless:plan --> comment.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --json) AS_JSON=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown: $1" >&2; usage; exit 2 ;;
  esac
done

[[ -n "$REPO" && -n "$ISSUE" ]] || { usage; exit 2; }
[[ "$ISSUE" =~ ^[0-9]+$ ]] || die "issue must be a number"

subs="$(gh api "repos/${REPO}/issues/${ISSUE}/sub_issues?per_page=100" | jq -c '
  [ .[] | {number, title: (.title // ""), state: ((.state // "") | ascii_downcase), url: (.html_url // "")} ]
  | sort_by(.number)
')"
prs="$(linked_prs_json "$REPO" "$ISSUE" all)"
comments="$(gh api "repos/${REPO}/issues/${ISSUE}/comments?per_page=100")"
plan="$(extract_plan_lines "$comments")"
plan="${plan%$'\n'}"
if [[ -z "$plan" ]]; then
  plan_json='[]'
else
  plan_json="$(printf '%s\n' "$plan" | jq -R -s 'split("\n") | map(select(length > 0))')"
fi

if [[ "$AS_JSON" -eq 1 ]]; then
  jq -n \
    --argjson issue "$ISSUE" \
    --argjson sub_issues "$subs" \
    --argjson pull_requests "$prs" \
    --argjson plan "$plan_json" \
    '{issue: $issue, sub_issues: $sub_issues, pull_requests: $pull_requests, plan: $plan}'
  exit 0
fi

echo "issue ${ISSUE}"
echo "sub-issues $(printf '%s' "$subs" | jq 'length')"
printf '%s' "$subs" | jq -r '.[] | [.number, .state, .title, .url] | @tsv'
echo "pull-requests $(printf '%s' "$prs" | jq 'length')"
printf '%s' "$prs" | jq -r '.[] | [.number, .state, .head, .url] | @tsv'
echo "plan $(printf '%s' "$plan_json" | jq 'length')"
if [[ -n "$plan" ]]; then
  printf '%s\n' "$plan"
fi
