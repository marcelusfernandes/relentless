# Shared lookups for idempotent planning scripts.
# Bash 3.2. Sourced, not executed.
# shellcheck shell=bash

# Stable slug of a title or key: lowercase, non-alphanumerics become single hyphens.
# Basic sed only, so this works with the sed shipped beside bash 3.2.
relentless_slug() {
  printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]/-/g; s/--*/-/g; s/^-//; s/-$//'
}

# Key recorded on an issue body, or empty when the marker is absent.
relentless_marker_key() {
  printf '%s\n' "$1" | sed -n 's/.*<!-- relentless:sub-task parent=[0-9][0-9]* key=\([a-z0-9][a-z0-9-]*\) -->.*/\1/p' | sed -n '1p'
}

# Marker key wins. Otherwise the slug of the title.
relentless_issue_key() {
  local body="$1" title="$2" key
  key="$(relentless_marker_key "$body")"
  if [[ -n "$key" ]]; then
    printf '%s\n' "$key"
    return 0
  fi
  relentless_slug "$title"
}

relentless_json_has_label() {
  printf '%s' "$1" | jq -e --arg label "$2" '.labels | index($label) != null' >/dev/null 2>&1
}

# Compact JSON, one native sub-issue per line, open and closed.
# Pages are capped so a short page ends the walk.
relentless_each_sub_issue() {
  local repo="$1" num="$2" page=1 raw count
  while true; do
    raw="$(gh api "repos/${repo}/issues/${num}/sub_issues?per_page=100&page=${page}")"
    count="$(printf '%s' "$raw" | jq 'length')"
    if [[ "$count" -eq 0 ]]; then
      break
    fi
    printf '%s' "$raw" | jq -c '.[] | {number,state,title,html_url,body:(.body // ""),labels:[((.labels // [])[] | .name)]}'
    if [[ "$count" -lt 100 ]]; then
      break
    fi
    page=$((page + 1))
    if [[ "$page" -gt 20 ]]; then
      echo "error: sub-issue list for #${num} exceeded 20 pages" >&2
      return 1
    fi
  done
}

# Parent issue number, or empty when this issue is not a sub-issue.
relentless_parent_number() {
  local repo="$1" num="$2" json
  # 404 means this issue is not a sub-issue. That is a normal lookup result.
  json="$(gh api "repos/${repo}/issues/${num}/parent" 2>/dev/null || true)"
  if printf '%s' "$json" | jq -e '.number' >/dev/null 2>&1; then
    printf '%s' "$json" | jq -r '.number'
  fi
}

# Read compact sub-issue lines from a file. A failed list is an error, not "none".
relentless_capture_sub_issues() {
  local dest="$1" repo="$2" num="$3"
  if ! relentless_each_sub_issue "$repo" "$num" >"$dest"; then
    return 1
  fi
}

# Lowest-numbered native sub-issue of the goal that is labeled epic.
# Open and closed both count. Issues that are not native sub-issues are invisible.
relentless_linked_epic() {
  local repo="$1" goal="$2" line num best="" best_num="" list
  list="$(mktemp)"
  if ! relentless_capture_sub_issues "$list" "$repo" "$goal"; then
    rm -f "$list"
    return 1
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    relentless_json_has_label "$line" epic || continue
    num="$(printf '%s' "$line" | jq -r '.number')"
    [[ "$num" =~ ^[0-9]+$ ]] || continue
    if [[ -z "$best_num" ]] || [[ "$num" -lt "$best_num" ]]; then
      best="$line"
      best_num="$num"
    fi
  done <"$list"
  rm -f "$list"
  if [[ -n "$best" ]]; then
    printf '%s\n' "$best"
  fi
}

# First direct sub-issue of PARENT whose key matches, as compact JSON.
relentless_match_sub_issue() {
  local repo="$1" parent="$2" key="$3" line got list
  list="$(mktemp)"
  if ! relentless_capture_sub_issues "$list" "$repo" "$parent"; then
    rm -f "$list"
    return 1
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    got="$(relentless_issue_key "$(printf '%s' "$line" | jq -r '.body // ""')" "$(printf '%s' "$line" | jq -r '.title // ""')")"
    if [[ -n "$got" && "$got" == "$key" ]]; then
      printf '%s\n' "$line"
      rm -f "$list"
      return 0
    fi
  done <"$list"
  rm -f "$list"
}

# Match KEY under PARENT, then under sibling epics of the same goal.
# When PARENT itself has no parent, its epic children are that goal's epics.
relentless_find_keyed_sub_issue() {
  local repo="$1" parent="$2" key="$3" goal="" line="" epic="" match="" list
  match="$(relentless_match_sub_issue "$repo" "$parent" "$key")"
  if [[ -n "$match" ]]; then
    printf '%s\n' "$match"
    return 0
  fi
  goal="$(relentless_parent_number "$repo" "$parent")"
  if [[ -z "$goal" ]]; then
    goal="$parent"
  fi
  list="$(mktemp)"
  if ! relentless_capture_sub_issues "$list" "$repo" "$goal"; then
    rm -f "$list"
    return 1
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    relentless_json_has_label "$line" epic || continue
    epic="$(printf '%s' "$line" | jq -r '.number')"
    [[ "$epic" == "$parent" ]] && continue
    match="$(relentless_match_sub_issue "$repo" "$epic" "$key")"
    if [[ -n "$match" ]]; then
      printf '%s\n' "$match"
      rm -f "$list"
      return 0
    fi
  done <"$list"
  rm -f "$list"
}

relentless_issue_url() {
  local repo="$1" line="$2" num url
  num="$(printf '%s' "$line" | jq -r '.number')"
  url="$(printf '%s' "$line" | jq -r '.html_url // empty')"
  if [[ -z "$url" || "$url" == "null" ]]; then
    url="https://github.com/${repo}/issues/${num}"
  fi
  printf '%s\n' "$url"
}

# URL, the parent-link reuse line, and existing=true. PARENT is the requested parent.
relentless_emit_reused_sub_issue() {
  local repo="$1" parent="$2" line="$3" num
  num="$(printf '%s' "$line" | jq -r '.number')"
  relentless_issue_url "$repo" "$line"
  printf 'existing: #%s sub-issue of #%s\n' "$num" "$parent"
  printf 'existing=true\n'
}

# Append the key marker when the body does not already have one.
relentless_stamp_key() {
  local repo="$1" num="$2" parent="$3" key="$4" body marker
  body="$(gh api "repos/${repo}/issues/${num}" --jq '.body // ""')"
  marker="<!-- relentless:sub-task parent=${parent} key=${key} -->"
  if printf '%s\n' "$body" | grep -F "$marker" >/dev/null 2>&1; then
    return 0
  fi
  if [[ -n "$(relentless_marker_key "$body")" ]]; then
    return 0
  fi
  body="${body}"$'\n'"${marker}"$'\n'
  jq -n --arg body "$body" '{body:$body}' | gh api -X PATCH "repos/${repo}/issues/${num}" --input - >/dev/null
}
