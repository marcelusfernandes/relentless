#!/usr/bin/env bash
# Complete an issue whose resolution needs no pull request.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/linked-work.sh
source "${SCRIPT_DIR}/lib/linked-work.sh"

usage() {
  echo "Usage: $(basename "$0") --repo OWNER/NAME --issue N"
  echo "For an open issue, post the result via comment-agent.sh with a body beginning"
  echo "with <!-- relentless:completion --> on its own line, followed by the verified outcome."
}

REPO="" ISSUE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; REPO="$2"; shift 2 ;;
    --issue) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; ISSUE="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ "$REPO" =~ ^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$ && "$ISSUE" =~ ^[1-9][0-9]*$ ]] || { usage >&2; exit 2; }

agent="${CLAUDE_AGENT:-}"
for role in "${RELENTLESS_ROLE:-}" "${agent##*:}"; do
  case "$role" in
    implementer|reviewer|qa|planner|documenter)
      die "only the orchestrator may complete an issue"
      ;;
  esac
done

TARGET="${REPO}#${ISSUE}"
ENDPOINT="repos/${REPO}/issues/${ISSUE}"

read_issue() {
  local issue
  issue="$(gh api "$ENDPOINT")" || die "could not read $TARGET"
  jq -ce --argjson number "$ISSUE" '
    select(.number == $number and (.state == "open" or .state == "closed"))
    | select((.updated_at | type) == "string" and (.updated_at | length) > 0)
    | select((.labels | type) == "array" and all(.labels[]; (.name | type) == "string"))
  ' <<<"$issue" || die "could not verify issue data for $TARGET"
}

guard_issue() {
  local issue="$1" reason
  reason="$(jq -r '
    [.labels[].name] as $labels
    | if .pull_request != null then "the target is a pull request"
      elif $labels | index("human:pending") then "a human decision is still pending"
      elif $labels | index("epic") then "use close-epic.sh for an epic"
      elif ($labels | index("state:review") or index("review:approved")) then "the issue is in the pull request review flow"
      elif .state == "closed" and .state_reason != "completed" then "the existing closure reason is not completed"
      else "" end
  ' <<<"$issue")"
  [[ -z "$reason" ]] || die "refusing to complete $TARGET: $reason"
}

read_pages() {
  local pages
  pages="$(gh api --paginate "$1")" || die "could not read $2 for $TARGET"
  jq -cse 'select(length > 0 and all(.[]; type == "array")) | add' <<<"$pages" ||
    die "could not verify $2 for $TARGET"
}

initial="$(read_issue)"
guard_issue "$initial"
subs="$(read_pages "$ENDPOINT/sub_issues?per_page=100" sub-issues)"
jq -e '
  all(.[]; .state == "closed" and (.labels | type) == "array"
      and all(.labels[]; (.name | type) == "string"))
' <<<"$subs" >/dev/null ||
  die "refusing to complete $TARGET: sub-issues are open or their state and labels could not be verified"
jq -e 'all(.[].labels[]; .name != "human:pending")' <<<"$subs" >/dev/null ||
  die "refusing to complete $TARGET: a sub-issue still has a pending human decision"
jq -e --arg repo "$REPO" 'all(.[]; .state_reason == "completed" and .pull_request == null
  and (.repository_url | ascii_downcase | endswith("/repos/" + ($repo | ascii_downcase))))' \
  <<<"$subs" >/dev/null || die "refusing to complete $TARGET: sub-issue completion in this repository could not be verified"

comments="$(read_pages "$ENDPOINT/comments?per_page=100" 'issue comments')"
jq -e 'all(.[]; (.created_at | type) == "string" and (.body | type) == "string")' <<<"$comments" >/dev/null ||
  die "could not verify issue comments for $TARGET"
plan_comments="$(jq -c '
  map(
    (.body | split("\n") | map(rtrimstr("\r"))) as $lines
    | select(
        ($lines | index("<!-- relentless:plan -->")) != null
        or ($lines[0] == "🤖 Orchestrator note"
            and $lines[2] == "<!-- relentless:author=agent -->"
            and $lines[3] == "<!-- relentless:comment key=plan -->")
      )
    | .created_at = (.updated_at // .created_at)
    | .body += "\n<!-- relentless:plan -->"
  )
' <<<"$comments")"
plan="$(extract_plan_lines "$plan_comments")"
if grep -qE '^-[[:space:]]\[ \][[:space:]]' <<<"$plan"; then
  die "refusing to complete $TARGET: the recorded plan has unchecked items"
fi

if [[ "$(jq -r .state <<<"$initial")" == "open" ]]; then
  last_plan_at="$(jq -r 'map(.created_at) | max // ""' <<<"$plan_comments")"
  jq -e --arg last_plan_at "$last_plan_at" '
    def app_bot:
      .user.type == "Bot" and (.performed_via_github_app.slug | type) == "string"
      and .user.login == (.performed_via_github_app.slug + "[bot]");
    def trusted_author:
      (.author_association | IN("OWNER", "MEMBER", "COLLABORATOR"))
      or app_bot;
    def lines: split("\n") | map(rtrimstr("\r") | select(test("^\\s*$") | not));
    def substantive: any(.[]; test("^\\s*(?:<!--|[>]|[-*] \\[[ xX]\\]|$)") | not);
    (([ .[] | select(.body | test("(?m)^<!-- relentless:decision[ >-]"))
               | (.updated_at // .created_at) ] + [$last_plan_at])
      | max // "") as $last_plan_or_decision
    | any(.[];
        . as $comment
        | (.body | lines) as $lines
        | trusted_author and (.updated_at // .created_at) >= $last_plan_or_decision
          and (($lines[0] // "") | startswith("🤖"))
          and $lines[1] == "<!-- relentless:author=agent -->"
          and all($lines[]; test("^<!-- relentless:(?:plan|decision|review)") | not)
          and ($lines[3:] | substantive)
          and (
            $lines[2] == "<!-- relentless:completion -->"
            or (($comment | app_bot) and $lines[0] == "🤖 Orchestrator note"
                and (($lines[2] // "") | test("^<!-- relentless:comment key=(?!(?:plan|decision|review|status|progress|refusal)(?:-| ))[a-z0-9][a-z0-9-]{0,39} -->$"))
                and $lines[-1] == "<!-- relentless-cloud:agent -->")
          ))
  ' <<<"$comments" >/dev/null ||
    die "refusing to complete $TARGET: no agent completion comment records the outcome (see --help)"

  # GitHub exposes textual child links inconsistently in timeline events. Scan the
  # open issues so a child with an explicit parent reference cannot be missed.
  open_issues="$(read_pages "repos/${REPO}/issues?state=open&per_page=100" 'open issues')"
  jq -e '
    all(.[]; (.number | type) == "number" and .state == "open"
            and (.body == null or (.body | type) == "string")
            and (.labels | type) == "array" and all(.labels[]; (.name | type) == "string"))
  ' <<<"$open_issues" >/dev/null || die "could not verify open issue data for $TARGET"
  blocker="$(jq -r --arg issue "$ISSUE" --arg plan "$plan" --argjson initial "$initial" '
    def explicit_ref($prefix; $number):
      test("(?im)^[ \\t]*(?:[-*] +)?(?:\\*\\*)?(?:" + $prefix
           + ")(?:\\*\\*)?[ \\t]+#" + $number + "(?![0-9])");
    def epic: any(.labels[]; .name == "epic");
    first(.[] | select(.pull_request == null and (.number | tostring) != $issue)
      | (.number | tostring) as $number
      | select(
          ((.body // "") | explicit_ref("Parent:"; $issue))
          or (epic and (
               ((.body // "") | explicit_ref("Relates to:?"; $issue))
               or (($initial.body // "") | explicit_ref("Relates to:?"; $number))
               or ($plan | test("(?<![[:alnum:]_/])#" + $number + "(?![0-9])"))
             ))
        )
      | "#\(.number)")
  ' <<<"$open_issues")" || die "could not verify open issue links for $TARGET"
  [[ -z "$blocker" ]] ||
    die "refusing to complete $TARGET: linked work $blocker is open"
fi

# The dollar-prefixed names in this query are GraphQL variables.
# shellcheck disable=SC2016
native_links="$(gh api graphql -f query='
  query($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) {
      issue(number: $number) {
        closedByPullRequestsReferences(first: 100, includeClosedPrs: false) { totalCount nodes { state } }
      }
    }
  }
' -f owner="${REPO%/*}" -f repo="${REPO#*/}" -F number="$ISSUE")" ||
  die "could not read native pull request links for $TARGET"
jq -ce 'select((.errors // []) == []) | .data.repository.issue' <<<"$native_links" | no_active_closing_pr ||
  die "refusing to complete $TARGET: a pull request is linked in GitHub or native links could not be verified"

timeline="$(read_pages "$ENDPOINT/timeline?per_page=100" timeline)"
jq -e '
  all(.[]; (.event | type) == "string")
  and all(.[] | select(.event == "cross-referenced") | .source.issue;
          type == "object" and (.pull_request == null or .state == "closed"))
' <<<"$timeline" >/dev/null ||
  die "refusing to complete $TARGET: a linked pull request is active or the timeline could not be verified"

prs="$(read_pages "repos/${REPO}/pulls?state=open&per_page=100" 'open pull requests')"
jq -e --arg repo "$REPO" --arg issue "$ISSUE" '
  def branch_link: .head.ref | test("^(?:[A-Za-z0-9._-]+/|relentless/issue-)" + $issue + "(?:$|[-_/])");
  def closing_link:
    (.body // "") | scan("(?i)(?:^|[^[:alnum:]_])(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)[[:space:]]+((?:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?)#([0-9]+)")
    | select(.[1] == $issue and (.[0] == "" or (.[0] | ascii_downcase) == ($repo | ascii_downcase)));
  all(.[]; (.head.ref | type) == "string" and (.body == null or (.body | type) == "string"))
  and all(.[]; (branch_link or any(closing_link; true)) | not)
' <<<"$prs" >/dev/null ||
  die "refusing to complete $TARGET: a linked pull request is active or open pull requests could not be verified"

# Read the labels again after scanning related work. The update sends the state
# and labels together so a retry can reconcile even if its response was lost.
[[ "$(read_pages "$ENDPOINT/sub_issues?per_page=100" sub-issues)" == "$subs" ]] ||
  die "refusing to complete $TARGET: sub-issues changed while checking linked work"
current="$(read_issue)"
guard_issue "$current"
jq -e --argjson initial "$initial" '
  def snapshot: {state, state_reason, updated_at, labels: ([.labels[].name] | sort)};
  snapshot == ($initial | snapshot)
' <<<"$current" >/dev/null ||
  die "refusing to complete $TARGET: the issue changed while checking its linked work; retry"
labels="$(jq -c '[.labels[].name] | sort' <<<"$current")"
expected="$(jq -c 'map(select(startswith("state:") | not)) + ["state:done"] | sort' <<<"$labels")"

if [[ "$(jq -r .state <<<"$current")" == "open" || "$labels" != "$expected" ]]; then
  # A retry with the right labels already present must not rewrite them.
  patch="$(jq -cn --argjson labels "$expected" --argjson before "$labels" --arg state "$(jq -r .state <<<"$current")" '
    (if $before == $labels then {} else {labels: $labels} end)
    + if $state == "open" then {state: "closed", state_reason: "completed"} else {} end
  ')"
  if ! gh api --method PATCH "$ENDPOINT" --input - <<<"$patch" >/dev/null; then
    echo "warning: completion update for $TARGET returned an error; checking GitHub for the outcome" >&2
  fi
fi

result="$(read_issue)"
jq -e --argjson expected "$expected" '
  [.labels[].name] as $actual
  | .state == "closed" and .state_reason == "completed"
    and ($actual | map(select(startswith("state:")))) == ["state:done"]
    and ($actual | index("human:pending")) == null
    and ($expected - $actual | length) == 0
' <<<"$result" >/dev/null ||
  die "could not verify $TARGET as closed/completed with state:done and its existing labels; reconcile and retry"

echo "completed $TARGET (closed/completed, state:done)"

if ! "${SCRIPT_DIR}/reconcile-issue.sh" --repo "$REPO" --issue "$ISSUE"; then
  echo "warning: $TARGET is completed; parent reconciliation needs a retry" >&2
fi
