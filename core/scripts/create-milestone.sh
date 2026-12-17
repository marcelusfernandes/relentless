#!/usr/bin/env bash
# create-milestone.sh — create a product-outcome milestone (Theme: subtitle + exit criterion).
# Usage:
#   create-milestone.sh --repo OWNER/NAME --title TEXT --outcome TEXT --exit-criterion TEXT \
#     [--deliverable TEXT] [--validates-with TEXT] [--depends-on TEXT] [--due YYYY-MM-DD] [--out-of-scope TEXT]
#
# A milestone with the same title (open or closed) is returned with existing=true.
set -euo pipefail

REPO="" TITLE="" OUTCOME="" EXIT_CRITERION="" DUE="" OUT_OF_SCOPE=""
DELIVERABLE="" VALIDATES="" DEPENDS=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME --title TEXT --outcome TEXT --exit-criterion TEXT \\
  [--deliverable TEXT] [--validates-with TEXT] [--depends-on TEXT] [--due YYYY-MM-DD] [--out-of-scope TEXT]

Title rule: "Theme: subtitle" (e.g. "Auth: user can sign in"). Prefer product outcomes over chore buckets.
An existing milestone with this exact title is reused (existing=true).
After creating the milestone, the planner MUST create-epic.sh (understanding parent) BEFORE sub-issues.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --title) TITLE="${2:-}"; shift 2 ;;
    --outcome) OUTCOME="${2:-}"; shift 2 ;;
    --exit-criterion) EXIT_CRITERION="${2:-}"; shift 2 ;;
    --deliverable) DELIVERABLE="${2:-}"; shift 2 ;;
    --validates-with) VALIDATES="${2:-}"; shift 2 ;;
    --depends-on) DEPENDS="${2:-}"; shift 2 ;;
    --due) DUE="${2:-}"; shift 2 ;;
    --out-of-scope) OUT_OF_SCOPE="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown: $1" >&2; usage; exit 2 ;;
  esac
done

[[ -n "$REPO" && -n "$TITLE" && -n "$OUTCOME" && -n "$EXIT_CRITERION" ]] || { usage; exit 2; }

if echo "$TITLE" | grep -qiE '^(sprint |chore|misc|backend chores|refactor)'; then
  echo "warn: title looks like a work bucket — prefer \"Theme: subtitle\" / \"User can …\"" >&2
fi
if ! echo "$TITLE" | grep -q ':'; then
  echo "warn: prefer \"Theme: subtitle\" title shape (lohra-ts / apollo)" >&2
fi

DESC=$(cat <<DESC
## Product outcome
${OUTCOME}

## Deliverable
${DELIVERABLE:-(same as outcome unless planner narrows)}

## Validates with
${VALIDATES:-${EXIT_CRITERION}}

## Depends on
${DEPENDS:-none}

## Success signals / exit criterion
${EXIT_CRITERION}

## Out of scope
${OUT_OF_SCOPE:-- (none listed)}
DESC
)

# Exact title match, open or closed. Lowest number wins if several share it.
existing_num=""
existing_url=""
page=1
while true; do
  raw="$(gh api "repos/${REPO}/milestones?state=all&per_page=100&page=${page}")"
  count="$(printf '%s' "$raw" | jq 'length')"
  if [[ "$count" -eq 0 ]]; then
    break
  fi
  list="$(mktemp)"
  if ! printf '%s' "$raw" | jq -c '.[]' >"$list"; then
    rm -f "$list"
    echo "error: could not read milestones" >&2
    exit 1
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    found_title="$(printf '%s' "$line" | jq -r '.title')"
    [[ "$found_title" == "$TITLE" ]] || continue
    found_num="$(printf '%s' "$line" | jq -r '.number')"
    found_url="$(printf '%s' "$line" | jq -r '.html_url // empty')"
    [[ "$found_num" =~ ^[0-9]+$ ]] || continue
    if [[ -z "$existing_num" ]] || [[ "$found_num" -lt "$existing_num" ]]; then
      existing_num="$found_num"
      existing_url="$found_url"
    fi
  done <"$list"
  rm -f "$list"
  if [[ "$count" -lt 100 ]]; then
    break
  fi
  page=$((page + 1))
  if [[ "$page" -gt 20 ]]; then
    echo "error: milestone list exceeded 20 pages" >&2
    exit 1
  fi
done
if [[ -n "$existing_num" ]]; then
  if [[ -z "$existing_url" || "$existing_url" == "null" ]]; then
    existing_url="https://github.com/${REPO}/milestone/${existing_num}"
  fi
  printf 'milestone #%s: %s\n' "$existing_num" "$existing_url"
  printf 'existing=true\n'
  echo "next: create-epic.sh --repo ${REPO} --milestone \"${TITLE}\" --title \"…\" --outcome \"…\" --exit-criterion \"…\"" >&2
  exit 0
fi

ARGS=(--method POST "repos/${REPO}/milestones" -f "title=${TITLE}" -f "description=${DESC}" -f state=open)
if [[ -n "$DUE" ]]; then
  ARGS+=(-f "due_on=${DUE}T23:59:59Z")
fi

gh api "${ARGS[@]}" --jq '"milestone #\(.number): \(.html_url)"'
echo "next: create-epic.sh --repo ${REPO} --milestone \"${TITLE}\" --title \"…\" --outcome \"…\" --exit-criterion \"…\"" >&2
