#!/usr/bin/env bash
# Shared lookups for work already linked to an issue: sub-issues, pull requests,
# and the plan checklist comment (<!-- relentless:plan -->).
# shellcheck shell=bash

# GitHub returns MERGED references even with includeClosedPrs: false. A
# truncated or malformed set cannot establish that there is no open PR.
no_active_closing_pr() {
  jq -e '
    .closedByPullRequestsReferences
    | .totalCount == 0 or (
        (.nodes | type) == "array" and (.nodes | length) == .totalCount
        and all(.nodes[]; .state == "MERGED" or .state == "CLOSED")
      )
  ' >/dev/null
}

# Print the issue number carried by a branch named <type>/<n>-<slug>.
# Returns 1 when the branch does not carry one.
issue_number_from_branch() {
  local branch="${1:-}"
  if [[ "$branch" =~ ^[A-Za-z0-9._-]+/([0-9]+)-[A-Za-z0-9] ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# One checklist line, or return 1 when the line is not a plan item.
normalize_plan_line() {
  local line="$1"
  line="$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  [[ -n "$line" ]] || return 1
  if printf '%s' "$line" | grep -qE '^- \[[ xX]\]'; then
    if printf '%s' "$line" | grep -qE '^- \[[ xX]\] .+'; then
      printf '%s\n' "$line"
      return 0
    fi
    return 1
  fi
  case "$line" in
    "#"*) return 1 ;;
    "<!--"*) return 1 ;;
  esac
  if printf '%s' "$line" | grep -qE '^- '; then
    line="${line#- }"
    line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    [[ -n "$line" ]] || return 1
  fi
  printf -- '- [ ] %s\n' "$line"
}

# Checklist lines from the latest plan comment. Empty when none were recorded.
# Comments JSON is the first argument.
extract_plan_lines() {
  local comments_json="$1" body
  body="$(printf '%s' "$comments_json" | jq -r '
    [ .[] | select((.body // "") | contains("<!-- relentless:plan -->")) ]
    | sort_by(.created_at // "")
    | if length == 0 then "" else (last.body // "") end
  ')"
  # intentional: no checklist lines yields an empty plan, not an error
  printf '%s\n' "$body" | tr -d '\r' | grep -E '^- \[[ xX]\] ' || true
}

# Append `Closes #N` when that exact line is not already in the body.
body_with_closes() {
  local body="$1" num="$2"
  body="${body%$'\n'}"
  if printf '%s\n' "$body" | grep -qE "(^|[^[:alnum:]_])Closes #${num}([^[:digit:]]|$)"; then
    printf '%s\n' "$body"
    return 0
  fi
  if [[ -z "$body" ]]; then
    printf 'Closes #%s\n' "$num"
    return 0
  fi
  printf '%s\n\nCloses #%s\n' "$body" "$num"
}

# JSON array of pull requests linked to ISSUE (body keyword, <type>/<n>- branch, or timeline).
# STATE is `all` or `open`.
linked_prs_json() {
  local repo="$1" issue="$2" state="$3" prs timeline
  prs="$(gh pr list --repo "$repo" --state "$state" --limit 100 \
    --json number,title,state,body,headRefName,url)"
  timeline="$(gh api "repos/${repo}/issues/${issue}/timeline?per_page=100")"
  jq -c -n --arg issue "$issue" --argjson prs "$prs" --argjson timeline "$timeline" '
    def norm:
      {
        number,
        title: (.title // ""),
        state: ((.state // "") | ascii_downcase),
        head: (.headRefName // ""),
        url: (.url // .html_url // ""),
        body: (.body // "")
      };
    def branch_hit($n):
      $n != "" and ((.head // "") | test("^[A-Za-z0-9._-]+/" + $n + "-[A-Za-z0-9]"));
    def body_hit($n):
      $n != "" and ((.body // "") | test("(?i)(^|[^[:alnum:]_])(close[sd]?|fix(e[sd])?|resolve[sd]?)[[:space:]]+#" + $n + "([^[:digit:]]|$)"));
    def from_timeline:
      [ $timeline[]?
        | select(.event == "cross-referenced")
        | .source.issue
        | select(type == "object" and .pull_request != null)
        | {
            number,
            title: (.title // ""),
            state: (if (.state // "") == "" then "open" else (.state | ascii_downcase) end),
            head: "",
            url: (.html_url // ""),
            body: ""
          }
      ];
    ($issue) as $n
    | ([ $prs[] | norm ]) as $list
    | (from_timeline) as $from_tl
    | ([ $from_tl[].number ]) as $tlnums
    | (
        [ $list[]
          | select(branch_hit($n) or body_hit($n) or (.number as $num | $tlnums | index($num) != null))
        ]
        + [ $from_tl[]
            | select(.number as $num | [ $list[].number ] | index($num) == null)
          ]
      )
    | group_by(.number)
    | map(
        ((map(select(.head != "" or .body != "")) | .[0]) // .[0])
        | {number, title, state, head, url}
      )
    | sort_by(.number)
  '
}

# One open pull request for HEAD or ISSUE, as JSON, or no output when none exists.
# Prefers the open PR whose head is HEAD, otherwise the lowest numbered open PR
# already linked to ISSUE.
existing_open_pr_json() {
  local repo="$1" head="$2" issue="$3" prs timeline="[]"
  prs="$(gh pr list --repo "$repo" --state open --limit 100 \
    --json number,title,state,body,headRefName,url)"
  if [[ -n "$issue" ]]; then
    timeline="$(gh api "repos/${repo}/issues/${issue}/timeline?per_page=100")"
  fi
  jq -c -n --arg issue "$issue" --arg head "$head" --argjson prs "$prs" --argjson timeline "$timeline" '
    def norm:
      {
        number,
        title: (.title // ""),
        state: ((.state // "") | ascii_downcase),
        head: (.headRefName // ""),
        url: (.url // .html_url // ""),
        body: (.body // "")
      };
    def branch_hit($n):
      $n != "" and ((.head // "") | test("^[A-Za-z0-9._-]+/" + $n + "-[A-Za-z0-9]"));
    def body_hit($n):
      $n != "" and ((.body // "") | test("(?i)(^|[^[:alnum:]_])(close[sd]?|fix(e[sd])?|resolve[sd]?)[[:space:]]+#" + $n + "([^[:digit:]]|$)"));
    def from_timeline:
      [ $timeline[]?
        | select(.event == "cross-referenced")
        | .source.issue
        | select(type == "object" and .pull_request != null)
        | {
            number,
            title: (.title // ""),
            state: (if (.state // "") == "" then "open" else (.state | ascii_downcase) end),
            head: "",
            url: (.html_url // ""),
            body: ""
          }
      ];
    ($issue) as $n
    | ([ $prs[] | norm | select(.state == "open") ]) as $list
    | (from_timeline | map(select(.state == "open"))) as $from_tl
    | ([ $from_tl[].number ]) as $tlnums
    | (
        [ $list[]
          | select(
              .head == $head
              or branch_hit($n)
              or body_hit($n)
              or (.number as $num | $tlnums | index($num) != null)
            )
        ]
        + [ $from_tl[]
            | select(.number as $num | [ $list[].number ] | index($num) == null)
          ]
      ) as $cands
    | ([ $cands[] | select(.head == $head) ] | sort_by(.number) | .[0]) as $by_head
    | if $by_head != null then $by_head | {number, title, state, head, url}
      elif $n == "" then empty
      else ($cands | sort_by(.number) | .[0] // empty) | {number, title, state, head, url}
      end
  '
}
