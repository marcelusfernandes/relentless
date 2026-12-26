#!/usr/bin/env bash
# Reconcile GitHub closure with workflow labels and reevaluate native epic parents.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/linked-work.sh
source "${SCRIPT_DIR}/lib/linked-work.sh"

usage() { echo "Usage: $(basename "$0") --repo OWNER/NAME --issue N [--local-only]"; }

REPO="" ISSUE="" LOCAL_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; REPO="$2"; shift 2 ;;
    --issue) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; ISSUE="$2"; shift 2 ;;
    --local-only) LOCAL_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ "$REPO" =~ ^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$ && "$ISSUE" =~ ^[1-9][0-9]*$ ]] || { usage >&2; exit 2; }

for agent in "${RELENTLESS_ROLE:-}" "${CLAUDE_AGENT:-}"; do
  case "${agent##*:}" in
    implementer|reviewer|qa|planner|documenter)
      die "only the orchestrator may reconcile an issue" ;;
  esac
done

issue_base="repos/${REPO}/issues"
# The dollar-prefixed name is a jq variable.
# shellcheck disable=SC2016
issue_fields='
  def valid_issue:
    .pull_request == null and (.number | type) == "number"
    and (.state == "open" or .state == "closed")
    and (.updated_at | type) == "string"
    and (.repository_url | type) == "string"
    and (.labels | type) == "array"
    and all(.labels[]; (.name | type) == "string")
    and (.body == null or (.body | type) == "string");
  def in_repo($repo):
    .repository_url | ascii_downcase | endswith("/repos/" + ($repo | ascii_downcase));
  def snapshot:
    {number, state, state_reason, updated_at, repository_url, body,
     labels: ([.labels[].name] | sort)};
'

read_issue() {
  local number="$1" result
  result="$(gh api "${issue_base}/${number}")" || die "could not read ${REPO}#${number}"
  jq -ce --argjson number "$number" --arg repo "$REPO" "${issue_fields}"'
    select(valid_issue and .number == $number and in_repo($repo)) | snapshot
  ' <<<"$result" || die "could not verify ${REPO}#${number} as an issue in $REPO"
}

read_pages() {
  local pages
  pages="$(gh api --paginate "$1")" || die "could not read $2"
  jq -cse 'select(length > 0 and all(.[]; type == "array")) | add' <<<"$pages" ||
    die "could not verify $2"
}

read_subs() {
  local number="$1" children
  children="$(read_pages "${issue_base}/${number}/sub_issues?per_page=100" "sub-issues of ${REPO}#${number}")"
  jq -ce "${issue_fields}"'
    select(all(.[]; valid_issue)) | map(snapshot) | sort_by(.number)
  ' <<<"$children" || die "could not verify sub-issues of ${REPO}#${number}"
}

read_native_links() {
  local number="$1" result
  # The dollar-prefixed names in this query are GraphQL variables.
  # shellcheck disable=SC2016
  result="$(gh api graphql -f query='
    query($owner: String!, $repo: String!, $number: Int!) {
      repository(owner: $owner, name: $repo) {
        issue(number: $number) {
          number
          parent { number repository { nameWithOwner } }
          closedByPullRequestsReferences(first: 100, includeClosedPrs: false) { totalCount nodes { state } }
        }
      }
    }
  ' -f owner="${REPO%/*}" -f repo="${REPO#*/}" -F number="$number")" ||
    die "could not read native links for ${REPO}#${number}"
  jq -ce --argjson number "$number" '
    select((.errors // []) == []) | .data.repository.issue
    | select(.number == $number and has("parent"))
    | select(.parent == null or ((.parent.number | type) == "number"
        and (.parent.repository.nameWithOwner | type) == "string"))
    | select((.closedByPullRequestsReferences.totalCount | type) == "number")
  ' <<<"$result" || die "could not verify native links for ${REPO}#${number}"
}

sync_closed_labels() {
  local number="$1" current="$2" endpoint="${issue_base}/${1}/labels"
  local stale label encoded
  jq -e '.state == "closed" and .state_reason == "completed"' <<<"$current" >/dev/null ||
    return 0
  jq -e 'all(.labels[]; (startswith("state:") | not) or test("^state:(todo|in-progress|blocked|review|done)$"))' \
    <<<"$current" >/dev/null || die "unrecognized workflow label on ${REPO}#${number}"
  stale="$(jq -r '.labels[] | select(startswith("state:") and . != "state:done")' <<<"$current")"
  if ! jq -e '.labels | index("state:done")' <<<"$current" >/dev/null; then
    [[ "$(read_issue "$number")" == "$current" ]] ||
      die "${REPO}#${number} changed before adding state:done"
    gh api --method POST "$endpoint" --input - <<<'{"labels":["state:done"]}' >/dev/null ||
      die "could not add state:done to ${REPO}#${number}; retry reconciliation"
  elif [[ -z "$stale" ]]; then
    return 0
  fi
  while IFS= read -r label; do
    [[ -n "$label" ]] || continue
    current="$(read_issue "$number")"
    jq -e '.state == "closed" and .state_reason == "completed" and (.labels | index("state:done"))' \
      <<<"$current" >/dev/null || die "${REPO}#${number} changed during reconciliation"
    encoded="$(jq -rn --arg label "$label" '$label | @uri')"
    if ! gh api --method DELETE "${endpoint}/${encoded}" >/dev/null; then
      # A concurrent reconciliation may have already removed this state label.
      current="$(read_issue "$number")"
      if jq -e --arg label "$label" '.labels | index($label)' <<<"$current" >/dev/null; then
        die "could not remove $label from ${REPO}#${number}; retry reconciliation"
      fi
    fi
  done <<<"$stale"
  current="$(read_issue "$number")"
  jq -e '
    .state == "closed" and .state_reason == "completed"
    and ([.labels[] | select(startswith("state:"))] == ["state:done"])
  ' <<<"$current" >/dev/null || die "could not verify state:done on ${REPO}#${number}; retry reconciliation"
  echo "reconciled ${REPO}#${number} (closed/completed, state:done)"
}

work_blocker() {
  local number="$1" issue="$2" native comments plan timeline
  native="$(read_native_links "$number")" || return 1
  if ! no_active_closing_pr <<<"$native"; then
    echo "${REPO}#${number} has an active or unverifiable linked pull request"
    return 0
  fi
  timeline="$(read_pages "${issue_base}/${number}/timeline?per_page=100" "timeline of ${REPO}#${number}")" || return 1
  jq -e '
    all(.[]; (.event | type) == "string")
    and all(.[] | select(.event == "cross-referenced") | .source.issue;
      type == "object" and (.pull_request == null or .state == "open" or .state == "closed"))
  ' <<<"$timeline" >/dev/null || die "could not verify pull request cross-references for ${REPO}#${number}"
  if jq -e 'any(.[]; .event == "cross-referenced" and .source.issue.pull_request != null
                       and .source.issue.state == "open")' <<<"$timeline" >/dev/null; then
    echo "${REPO}#${number} has an active cross-referenced pull request"
    return 0
  fi
  comments="$(read_pages "${issue_base}/${number}/comments?per_page=100" "comments of ${REPO}#${number}")" || return 1
  jq -e 'all(.[]; (.created_at | type) == "string" and (.body | type) == "string")' <<<"$comments" >/dev/null ||
    die "could not verify issue comments for ${REPO}#${number}"
  plan="$(extract_plan_lines "$comments")"
  if grep -qE '^[[:space:]]*[-+*][[:space:]]+\[ \]([[:space:]]|$)' <<<"$plan" ||
     jq -er '.body // ""' <<<"$issue" | grep -E '^[[:space:]]*([-+*]|[0-9]+[.)])[[:space:]]+\[ \]([[:space:]]|$)' >/dev/null; then
    echo "${REPO}#${number} has an incomplete checklist"
  fi
  return 0
}

skip_epic() { echo "left ${REPO}#${1} open: $2"; }

close_ready_epic() {
  local number="$1" issue="$2" required_child="$3"
  local subs blocker child child_number result
  if jq -e 'any(.labels[]; . == "human:pending" or . == "state:blocked" or . == "state:done"
                   or . == "state:review" or startswith("review:"))' <<<"$issue" >/dev/null; then
    skip_epic "$number" "epic has a pending decision, conflicting state, or pull request review"
    return 0
  fi
  subs="$(read_subs "$number")"
  if ! jq -e --arg repo "$REPO" --arg required_child "$required_child" "${issue_fields}"'
    length > 0
    and ($required_child == "" or any(.[]; (.number | tostring) == $required_child))
    and all(.[]; in_repo($repo) and .state == "closed" and .state_reason == "completed"
      and all(.labels[]; . != "human:pending" and . != "state:blocked" and . != "state:review"
                         and (. == "review:approved" or (startswith("review:") | not))))
  ' <<<"$subs" >/dev/null; then
    skip_epic "$number" "native sub-issues must all belong to this repository, be closed as completed, and have no pending decision, block, or conflicting review"
    return 0
  fi

  blocker="$(work_blocker "$number" "$issue")" || die "could not verify linked work for ${REPO}#${number}"
  if [[ -n "$blocker" ]]; then
    skip_epic "$number" "$blocker"
    return 0
  fi
  while IFS= read -r child; do
    child_number="$(jq -r .number <<<"$child")"
    blocker="$(work_blocker "$child_number" "$child")" || die "could not verify linked work for ${REPO}#${child_number}"
    if [[ -n "$blocker" ]]; then
      skip_epic "$number" "$blocker"
      return 0
    fi
  done < <(jq -c '.[]' <<<"$subs")

  [[ "$(read_subs "$number")" == "$subs" && "$(read_issue "$number")" == "$issue" ]] ||
    die "${REPO}#${number} or its sub-issues changed during validation; retry reconciliation"

  if ! gh api --method PATCH "${issue_base}/${number}" --input - \
      <<<'{"state":"closed","state_reason":"completed"}' >/dev/null; then
    echo "warning: close request for ${REPO}#${number} returned an error; verifying the outcome" >&2
  fi
  result="$(read_issue "$number")"
  jq -e '.state == "closed" and .state_reason == "completed"' <<<"$result" >/dev/null ||
    die "could not verify ${REPO}#${number} closed as completed; retry reconciliation"
  sync_closed_labels "$number" "$result"
  echo "closed epic ${REPO}#${number}"
}

number="$ISSUE"
required_child=""
visited=" "
while [[ -n "$number" ]]; do
  case "$visited" in
    *" $number "*) die "cycle in native issue parents at ${REPO}#${number}" ;;
  esac
  visited="${visited}${number} "
  issue="$(read_issue "$number")"
  if [[ -n "$required_child" ]] && ! jq -e '.labels | index("epic")' <<<"$issue" >/dev/null; then
    break
  fi
  if [[ "$(jq -r '.state' <<<"$issue")" == "open" ]]; then
    if ! jq -e '.labels | index("epic")' <<<"$issue" >/dev/null; then
      break
    fi
    close_ready_epic "$number" "$issue" "$required_child"
    issue="$(read_issue "$number")"
    [[ "$(jq -r '.state' <<<"$issue")" == "closed" ]] || break
  else
    sync_closed_labels "$number" "$issue"
    issue="$(read_issue "$number")"
    jq -e '.state == "closed" and .state_reason == "completed" and (.labels | index("human:pending") | not)' \
      <<<"$issue" >/dev/null || break
  fi
  [[ "$LOCAL_ONLY" -eq 0 ]] || break
  links="$(read_native_links "$number")"
  required_child="$number"
  number="$(jq -r --arg repo "$REPO" '
    .parent | select(. != null)
    | select((.repository.nameWithOwner | ascii_downcase) == ($repo | ascii_downcase))
    | .number
  ' <<<"$links")"
done
