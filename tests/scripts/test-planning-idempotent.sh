#!/usr/bin/env bash
# Idempotent planning: linked epic reuse, sub-issue keys, milestone titles.
# The goal lookup reads native sub-issues only. An older epic that was never
# linked is left in place, and another epic is created beside it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
STUB="$TMP/bin"
mkdir -p "$STUB"
JQ_BIN="$(command -v jq)"
STUB_PATH="$STUB:$(dirname "$JQ_BIN"):/usr/bin:/bin"

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

cat >"$STUB/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${GH_LOG:-/dev/null}"

die() { printf 'stub: %s\n' "$*" >&2; exit 1; }

issue_path() { printf '%s/issues/%s.json' "$GH_STATE" "$1"; }

apply_jq() {
  local raw="$1"
  if [[ -n "${JQ_FILTER:-}" ]]; then
    printf '%s' "$raw" | jq -r "$JQ_FILTER"
  else
    printf '%s\n' "$raw"
  fi
}

if [[ "${1:-}" == "issue" && "${2:-}" == "create" ]]; then
  shift 2
  title="" body="" ms="" repo=""
  label_names=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) repo="$2"; shift 2 ;;
      --title) title="$2"; shift 2 ;;
      --body) body="$2"; shift 2 ;;
      --body-file) body="$(cat "$2")"; shift 2 ;;
      --label) label_names+=("$2"); shift 2 ;;
      --milestone) ms="$2"; shift 2 ;;
      *) die "unknown issue-create arg $1" ;;
    esac
  done
  [[ -n "$repo" && -n "$title" ]] || die "issue create missing repo or title"
  next="$(cat "$GH_STATE/next")"
  printf '%s\n' "$((next + 1))" >"$GH_STATE/next"
  id=$((next + 1000))
  url="https://github.com/${repo}/issues/${next}"
  labels_json='[]'
  if [[ "${#label_names[@]}" -gt 0 ]]; then
    for name in "${label_names[@]}"; do
      labels_json="$(printf '%s' "$labels_json" | jq -c --arg n "$name" '. + [{name:$n}]')"
    done
  fi
  if [[ -n "$ms" ]]; then
    ms_json="$(jq -n --arg t "$ms" '{title:$t}')"
  else
    ms_json='null'
  fi
  jq -n \
    --argjson number "$next" \
    --argjson id "$id" \
    --arg title "$title" \
    --arg body "$body" \
    --arg url "$url" \
    --argjson labels "$labels_json" \
    --argjson milestone "$ms_json" \
    '{number:$number,id:$id,title:$title,state:"open",html_url:$url,body:$body,labels:$labels,milestone:$milestone}' \
    >"$(issue_path "$next")"
  printf 'issue %s\n' "$next" >>"$GH_STATE/creates"
  printf '%s\n' "$url"
  exit 0
fi

[[ "${1:-}" == "api" ]] || die "unknown gh command ${1:-}"
shift
method="GET"
JQ_FILTER=""
input_mode=0
endpoint=""
fields=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --paginate) shift ;;
    --method|-X) method="$2"; shift 2 ;;
    --jq) JQ_FILTER="$2"; shift 2 ;;
    --input)
      input_mode=1
      shift
      [[ "${1:-}" == "-" ]] && shift
      ;;
    -f|-F) fields+=("$2"); shift 2 ;;
    *)
      [[ -z "$endpoint" ]] || die "extra arg $1"
      endpoint="$1"
      shift
      ;;
  esac
done
[[ -n "$endpoint" ]] || die "missing endpoint"

stdin_body=""
if [[ "$input_mode" -eq 1 ]]; then
  stdin_body="$(cat)"
fi

page=1
case "$endpoint" in
  *\&page=*)
    page="${endpoint#*&page=}"
    page="${page%%&*}"
    ;;
  *\?page=*)
    page="${endpoint#*\?page=}"
    page="${page%%&*}"
    ;;
esac
path="${endpoint%%\?*}"

field_value() {
  local want="$1" i kv key val
  i=0
  while [[ "$i" -lt "${#fields[@]}" ]]; do
    kv="${fields[$i]}"
    key="${kv%%=*}"
    val="${kv#*=}"
    if [[ "$key" == "$want" ]]; then
      printf '%s' "$val"
      return 0
    fi
    i=$((i + 1))
  done
}

issue_num_from() { # suffix regex group is the number before suffix
  local suffix="$1"
  printf '%s' "$path" | sed -n "s|^repos/.*/issues/\\([0-9][0-9]*\\)${suffix}\$|\\1|p"
}

if [[ "$method" == "GET" && "$path" == *"/sub_issues" ]]; then
  num="$(issue_num_from "/sub_issues")"
  [[ -n "$num" ]] || die "bad sub_issues path $path"
  if [[ "$page" != "1" ]]; then
    apply_jq '[]'
    exit 0
  fi
  children="$GH_STATE/children/$num"
  files=()
  if [[ -f "$children" ]]; then
    while IFS= read -r n; do
      [[ -n "$n" ]] || continue
      files+=("$(issue_path "$n")")
    done <"$children"
  fi
  if [[ "${#files[@]}" -eq 0 ]]; then
    apply_jq '[]'
  else
    apply_jq "$(jq -s '.' "${files[@]}")"
  fi
  exit 0
fi

if [[ "$method" == "GET" && "$path" == *"/parent" ]]; then
  num="$(issue_num_from "/parent")"
  [[ -n "$num" ]] || die "bad parent path $path"
  if [[ -f "$GH_STATE/parent/$num" ]]; then
    apply_jq "$(printf '{"number":%s}\n' "$(cat "$GH_STATE/parent/$num")")"
    exit 0
  fi
  die "no parent for #$num"
fi

if [[ "$method" == "POST" && "$path" == *"/sub_issues" ]]; then
  parent="$(issue_num_from "/sub_issues")"
  [[ -n "$parent" ]] || die "bad link path $path"
  sid="$(printf '%s' "$stdin_body" | jq -r '.sub_issue_id')"
  found=""
  for f in "$GH_STATE"/issues/*.json; do
    [[ -f "$f" ]] || continue
    if [[ "$(jq -r '.id' "$f")" == "$sid" ]]; then
      found="$f"
      break
    fi
  done
  [[ -n "$found" ]] || die "unknown sub_issue_id $sid"
  child="$(jq -r '.number' "$found")"
  mkdir -p "$GH_STATE/children" "$GH_STATE/parent"
  if [[ ! -f "$GH_STATE/children/$parent" ]] || ! grep -qx "$child" "$GH_STATE/children/$parent"; then
    printf '%s\n' "$child" >>"$GH_STATE/children/$parent"
  fi
  printf '%s\n' "$parent" >"$GH_STATE/parent/$child"
  printf 'link %s %s\n' "$parent" "$child" >>"$GH_STATE/links"
  apply_jq "$(printf '{"number":%s}\n' "$child")"
  exit 0
fi

if [[ "$method" == "PATCH" && "$path" == repos/*/issues/* ]]; then
  num="$(issue_num_from "")"
  [[ -n "$num" && -f "$(issue_path "$num")" ]] || die "patch missing #$num"
  file="$(issue_path "$num")"
  if [[ -n "$stdin_body" ]]; then
    new_body="$(printf '%s' "$stdin_body" | jq -r '.body // empty')"
    if [[ -n "$new_body" ]]; then
      updated="$(jq --arg b "$new_body" '.body=$b' "$file")"
      printf '%s\n' "$updated" >"$file"
    fi
  fi
  ms_num="$(field_value milestone || true)"
  if [[ -n "$ms_num" ]]; then
    updated="$(jq --argjson m "$ms_num" '.milestone={number:$m}' "$file")"
    printf '%s\n' "$updated" >"$file"
  fi
  apply_jq "$(cat "$file")"
  exit 0
fi

if [[ "$method" == "GET" && "$path" == repos/*/issues/* ]]; then
  num="$(issue_num_from "")"
  [[ -n "$num" && -f "$(issue_path "$num")" ]] || die "missing issue #$num ($path)"
  apply_jq "$(cat "$(issue_path "$num")")"
  exit 0
fi

if [[ "$method" == "GET" && "$path" == repos/*/milestones ]]; then
  if [[ "$page" != "1" ]]; then
    apply_jq '[]'
    exit 0
  fi
  files=()
  for f in "$GH_STATE"/milestones/*.json; do
    [[ -f "$f" ]] || continue
    files+=("$f")
  done
  if [[ "${#files[@]}" -eq 0 ]]; then
    apply_jq '[]'
  else
    apply_jq "$(jq -s '.' "${files[@]}")"
  fi
  exit 0
fi

if [[ "$method" == "POST" && "$path" == repos/*/milestones ]]; then
  title="$(field_value title)"
  [[ -n "$title" ]] || die "milestone create missing title"
  next="$(cat "$GH_STATE/ms-next")"
  printf '%s\n' "$((next + 1))" >"$GH_STATE/ms-next"
  url="https://github.com/o/r/milestone/${next}"
  jq -n --argjson number "$next" --arg title "$title" --arg url "$url" \
    '{number:$number,title:$title,state:"open",html_url:$url}' \
    >"$GH_STATE/milestones/$next.json"
  printf 'milestone %s\n' "$next" >>"$GH_STATE/creates"
  apply_jq "$(cat "$GH_STATE/milestones/$next.json")"
  exit 0
fi

die "unhandled $method $endpoint"
EOF
chmod +x "$STUB/gh"

STATE=""
rc=0
out=""
err=""

setup() {
  STATE="$(mktemp -d "$TMP/state.XXXXXX")"
  mkdir -p "$STATE/issues" "$STATE/children" "$STATE/parent" "$STATE/milestones"
  printf '100\n' >"$STATE/next"
  printf '20\n' >"$STATE/ms-next"
  : >"$STATE/creates"
  : >"$STATE/links"
  : >"$STATE/gh.log"
}

seed_issue() { # num title state body labels_csv [milestone_number]
  local num="$1" title="$2" state="$3" body="$4" labels_csv="$5" ms_num="${6:-}"
  local labels_json='[]' name old_ifs ms_json id url
  if [[ -n "$labels_csv" ]]; then
    old_ifs="$IFS"
    IFS=','
    for name in $labels_csv; do
      labels_json="$(printf '%s' "$labels_json" | jq -c --arg n "$name" '. + [{name:$n}]')"
    done
    IFS="$old_ifs"
  fi
  if [[ -n "$ms_num" ]]; then
    ms_json="$(jq -n --argjson n "$ms_num" '{number:$n}')"
  else
    ms_json='null'
  fi
  id=$((num + 1000))
  url="https://github.com/o/r/issues/${num}"
  jq -n \
    --argjson number "$num" \
    --argjson id "$id" \
    --arg title "$title" \
    --arg state "$state" \
    --arg body "$body" \
    --arg url "$url" \
    --argjson labels "$labels_json" \
    --argjson milestone "$ms_json" \
    '{number:$number,id:$id,title:$title,state:$state,html_url:$url,body:$body,labels:$labels,milestone:$milestone}' \
    >"$STATE/issues/$num.json"
}

seed_child() { # parent child
  mkdir -p "$STATE/children" "$STATE/parent"
  printf '%s\n' "$2" >>"$STATE/children/$1"
  printf '%s\n' "$1" >"$STATE/parent/$2"
}

seed_milestone() { # num title state
  jq -n --argjson number "$1" --arg title "$2" --arg state "$3" \
    --arg url "https://github.com/o/r/milestone/$1" \
    '{number:$number,title:$title,state:$state,html_url:$url}' \
    >"$STATE/milestones/$1.json"
}

run() {
  local script="$1"
  shift
  : >"$STATE/gh.log"
  set +e
  PATH="$STUB_PATH" GH_STATE="$STATE" GH_LOG="$STATE/gh.log" \
    "$BASH" "$ROOT/core/scripts/$script" "$@" >"$STATE/out" 2>"$STATE/err"
  rc=$?
  set -e
  out="$(cat "$STATE/out")"
  err="$(cat "$STATE/err")"
}

need_rc() {
  if [[ "$rc" -ne "$1" ]]; then
    bad "rc=$rc want=$1 stdout=[$out] stderr=[$err]"
    return 1
  fi
  ok
}

need_out() {
  if [[ "$out" != *"$1"* ]]; then
    bad "stdout missing [$1] got [$out] stderr=[$err]"
    return 1
  fi
  ok
}

need_absent() {
  if [[ "$out" == *"$1"* ]]; then
    bad "stdout unexpectedly contains [$1] got [$out]"
    return 1
  fi
  ok
}

EPIC_ARGS=(--repo o/r --title "Wave: understanding" --milestone "Theme: subtitle" --outcome "Ship the wave" --exit-criterion "Tests pass" --goal 1)

test_open_linked_epic_is_reused() {
  setup
  seed_issue 1 "Goal" open "" ""
  seed_issue 4 "A task" open "" "enhancement"
  seed_issue 8 "Wave epic" open "" "epic,state:todo"
  seed_child 1 4
  seed_child 1 8
  run create-epic.sh "${EPIC_ARGS[@]}"
  need_rc 0 || return
  need_out "epic #8: https://github.com/o/r/issues/8" || return
  need_out "existing=true" || return
  if [[ -s "$STATE/creates" ]]; then
    bad "created a second epic: $(cat "$STATE/creates")"
  else
    ok
  fi
}

test_closed_linked_epic_is_reused() {
  setup
  seed_issue 1 "Goal" open "" ""
  seed_issue 4 "A task" open "" "enhancement"
  seed_issue 9 "Old epic" closed "" "epic"
  seed_child 1 4
  seed_child 1 9
  run create-epic.sh "${EPIC_ARGS[@]}"
  need_rc 0 || return
  need_out "epic #9: https://github.com/o/r/issues/9" || return
  need_out "existing=true" || return
  need_absent "epic #4:" || return
  if [[ -s "$STATE/creates" ]]; then
    bad "created a second epic for a closed linked epic"
  else
    ok
  fi
}

test_lowest_linked_epic_is_reused() {
  setup
  seed_issue 1 "Goal" open "" ""
  seed_issue 6 "Later epic" open "" "epic"
  seed_issue 4 "Earlier epic" closed "" "epic"
  seed_child 1 6
  seed_child 1 4
  run create-epic.sh "${EPIC_ARGS[@]}"
  need_rc 0 || return
  need_out "epic #4: https://github.com/o/r/issues/4" || return
  need_out "existing=true" || return
  if [[ -s "$STATE/creates" ]]; then
    bad "created an epic while two were already linked"
  else
    ok
  fi
}

test_new_epic_is_linked() {
  setup
  seed_issue 1 "Goal" open "" ""
  run create-epic.sh "${EPIC_ARGS[@]}"
  need_rc 0 || return
  need_out "epic #100: https://github.com/o/r/issues/100" || return
  need_absent "existing=true" || return
  if grep -qx 100 "$STATE/children/1" && grep -qx 'link 1 100' "$STATE/links"; then
    ok
  else
    bad "new epic was not linked to the goal"
    return
  fi
  if jq -e '.labels | any(.name=="epic")' "$STATE/issues/100.json" >/dev/null \
    && jq -r '.body' "$STATE/issues/100.json" | grep -F 'parent=1 key=epic' >/dev/null; then
    ok
  else
    bad "new epic missing epic label or key marker"
    return
  fi
  run create-epic.sh "${EPIC_ARGS[@]}"
  need_rc 0 || return
  need_out "epic #100: https://github.com/o/r/issues/100" || return
  need_out "existing=true" || return
  if [[ "$(grep -c '^issue ' "$STATE/creates")" -eq 1 ]]; then
    ok
  else
    bad "repeat created another epic: $(cat "$STATE/creates")"
  fi
}

# Lookup reads native sub-issues of the goal only. Issue 5 is labeled epic and
# was never linked, so it stays in place and a second epic is created.
test_unlinked_epic_is_not_found() {
  setup
  seed_issue 1 "Goal" open "" ""
  seed_issue 5 "Older epic" open "never linked" "epic"
  run create-epic.sh "${EPIC_ARGS[@]}"
  need_rc 0 || return
  need_out "epic #100: https://github.com/o/r/issues/100" || return
  need_absent "existing=true" || return
  need_absent "epic #5:" || return
  if [[ -f "$STATE/children/1" ]] && grep -qx 5 "$STATE/children/1"; then
    bad "unlinked epic was recorded as a sub-issue of the goal"
    return
  fi
  ok
  if [[ ! -f "$STATE/issues/5.json" || ! -f "$STATE/issues/100.json" ]]; then
    bad "expected both the unlinked epic and the new epic to exist"
    return
  fi
  ok
  run create-epic.sh "${EPIC_ARGS[@]}"
  need_rc 0 || return
  need_out "existing=true" || return
  need_out "epic #100:" || return
  need_absent "epic #5:" || return
  epics=0
  for f in "$STATE"/issues/*.json; do
    if jq -e '.labels | any(.name=="epic")' "$f" >/dev/null; then
      epics=$((epics + 1))
    fi
  done
  if [[ "$epics" -eq 2 ]]; then
    ok
  else
    bad "expected the unlinked epic and the linked epic to both remain, got $epics"
  fi
}

test_sub_issue_key_reused_under_same_parent() {
  setup
  seed_issue 1 "Goal" open "" ""
  seed_issue 2 "Epic" open "" "epic"
  seed_child 1 2
  body="$TMP/body.md"
  printf 'body\n' >"$body"
  run create-issue.sh --repo o/r --title "Add the form" --parent 2 --body-file "$body" --type enhancement
  need_rc 0 || return
  need_out "https://github.com/o/r/issues/100" || return
  need_absent "existing=true" || return
  if grep -qx 100 "$STATE/children/2" \
    && jq -r '.body' "$STATE/issues/100.json" | grep -F 'parent=2 key=add-the-form' >/dev/null; then
    ok
  else
    bad "new sub-issue was not linked with its title slug"
    return
  fi
  run create-issue.sh --repo o/r --title "Add the form" --parent 2 --body-file "$body"
  need_rc 0 || return
  need_out "https://github.com/o/r/issues/100" || return
  need_out "existing=true" || return
  if [[ "$(grep -c '^issue ' "$STATE/creates")" -eq 1 ]]; then
    ok
  else
    bad "same parent and title slug created a duplicate"
  fi
}

test_sub_issue_key_reused_under_sibling_epic() {
  setup
  seed_issue 1 "Goal" open "" ""
  seed_issue 2 "Epic A" open "" "epic"
  seed_issue 3 "Epic B" open "" "epic"
  seed_issue 11 "Other work" open "<!-- relentless:sub-task parent=2 key=wire-login -->" "enhancement"
  seed_child 1 2
  seed_child 1 3
  seed_child 2 11
  body="$TMP/body.md"
  printf 'body\n' >"$body"
  run create-issue.sh --repo o/r --title "Unrelated title" --parent 3 --key wire-login --body-file "$body"
  need_rc 0 || return
  need_out "https://github.com/o/r/issues/11" || return
  need_out "existing=true" || return
  if [[ -s "$STATE/creates" ]]; then
    bad "sibling epic key created a duplicate sub-issue"
  else
    ok
  fi
  seed_issue 12 "Loose issue" open "" "enhancement"
  run add-sub-issue.sh --repo o/r --parent 3 --child 12 --key wire-login
  need_rc 0 || return
  need_out "https://github.com/o/r/issues/11" || return
  need_out "existing=true" || return
  need_absent "ok: #12" || return
  if [[ -f "$STATE/children/3" ]] && grep -qx 12 "$STATE/children/3"; then
    bad "add-sub-issue linked a duplicate key under the sibling epic"
  else
    ok
  fi
}

test_add_sub_issue_links_when_key_is_new() {
  setup
  seed_issue 2 "Epic" open "" "epic"
  seed_issue 13 "Ship the form" open "" "enhancement"
  run add-sub-issue.sh --repo o/r --parent 2 --child 13
  need_rc 0 || return
  need_out "ok: #13 (id=1013) is now a sub-issue of #2" || return
  need_absent "existing=true" || return
  if grep -qx 13 "$STATE/children/2" \
    && jq -r '.body' "$STATE/issues/13.json" | grep -F 'parent=2 key=ship-the-form' >/dev/null; then
    ok
  else
    bad "add-sub-issue did not link and stamp a new key"
  fi
}

test_milestone_title_is_reused() {
  setup
  seed_milestone 2 "Other: work" open
  seed_milestone 4 "Theme: subtitle" closed
  run create-milestone.sh --repo o/r --title "Theme: subtitle" \
    --outcome "Ship it" --exit-criterion "Tests pass"
  need_rc 0 || return
  need_out "milestone #4: https://github.com/o/r/milestone/4" || return
  need_out "existing=true" || return
  if grep -q '^milestone ' "$STATE/creates"; then
    bad "identical milestone title created a duplicate"
  else
    ok
  fi
  run create-milestone.sh --repo o/r --title "Next: fresh outcome" \
    --outcome "Ship it" --exit-criterion "Tests pass"
  need_rc 0 || return
  need_out "milestone #20: https://github.com/o/r/milestone/20" || return
  need_absent "existing=true" || return
  run create-milestone.sh --repo o/r --title "Next: fresh outcome" \
    --outcome "Ship it" --exit-criterion "Tests pass"
  need_rc 0 || return
  need_out "milestone #20: https://github.com/o/r/milestone/20" || return
  need_out "existing=true" || return
  if [[ "$(grep -c '^milestone ' "$STATE/creates")" -eq 1 ]]; then
    ok
  else
    bad "repeat milestone title created another milestone: $(cat "$STATE/creates")"
  fi
}

test_briefs_keep_triage_and_goal_lookup() {
  local f
  for f in agents/orchestrator.md .codex/agents/orchestrator.toml agents/planner.md .codex/agents/planner.toml; do
    if grep -q 'create-epic.sh --goal' "$ROOT/$f" && grep -q 'was never linked' "$ROOT/$f"; then
      ok
    else
      bad "$f missing the goal lookup rule or the unlinked-epic limit"
    fi
  done
  for f in agents/orchestrator.md .codex/agents/orchestrator.toml; do
    if grep -q 'Already decomposed: any issue that already has sub-issues' "$ROOT/$f"; then
      ok
    else
      bad "$f lost the lightweight triage rule"
    fi
  done
}

test_open_linked_epic_is_reused
test_closed_linked_epic_is_reused
test_lowest_linked_epic_is_reused
test_new_epic_is_linked
test_unlinked_epic_is_not_found
test_sub_issue_key_reused_under_same_parent
test_sub_issue_key_reused_under_sibling_epic
test_add_sub_issue_links_when_key_is_new
test_milestone_title_is_reused
test_briefs_keep_triage_and_goal_lookup

printf 'pass=%s fail=%s\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
