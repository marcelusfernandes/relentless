#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export FIXTURE="$TMP/fixture.json" MUTATIONS="$TMP/mutations"
export PATH="$TMP:$PATH"
export RELENTLESS_ROLE=orchestrator CLAUDE_AGENT=
cat > "$TMP/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api ]]
shift
method=GET
case "$1" in
  --paginate) shift ;;
  --method) method="$2"; shift 2 ;;
esac
endpoint="$1"
if [[ "$endpoint" == graphql ]]; then
  number="${*: -1}"
  jq -c --arg n "${number#number=}" '
    {data:{repository:{issue: {
      number: ($n | tonumber), parent: (.parents[$n] // null),
      closedByPullRequestsReferences:(.references[$n] // {totalCount: (.active[$n] // 0)})
    }}}}
  ' "$FIXTURE"
  exit
fi
case "$endpoint" in
  repos/acme/demo/issues/*) path="${endpoint#repos/acme/demo/issues/}" ;;
  *) echo "unexpected endpoint $endpoint" >&2; exit 1 ;;
esac
number="${path%%/*}"
case "$method:$path" in
  GET:*/sub_issues*)
    jq -c --arg n "$number" '
      . as $db | [ (.children[$n] // [])[] | $db.issues[tostring] ]
      | .[:1], .[1:]
    ' "$FIXTURE"
    ;;
  GET:*/comments*)
    jq -c --arg n "$number" '.comments[$n] // []' "$FIXTURE"
    if [[ "${REOPEN_CHILD:-0}" == 1 && "$number" == 2 ]]; then
      jq '.issues["2"].state = "open"' "$FIXTURE" > "$FIXTURE.tmp"
      mv "$FIXTURE.tmp" "$FIXTURE"
    fi
    ;;
  GET:*/timeline*)
    jq -c --arg n "$number" '.timeline[$n] // []' "$FIXTURE" ;;
  GET:*) jq -ec --arg n "$number" '.issues[$n]' "$FIXTURE" ;;
  POST:*/labels)
    [[ "$(jq -c .)" == '{"labels":["state:done"]}' ]]
    jq --arg n "$number" '
      .issues[$n].labels += [{name:"state:done"},{name:"concurrent:annotation"}]
    ' "$FIXTURE" > "$FIXTURE.tmp"
    ;;
  DELETE:*/labels/state%3A*)
    label="state:${path##*%3A}"
    jq --arg n "$number" --arg label "$label" '
      .issues[$n].labels |= map(select(.name != $label))
    ' "$FIXTURE" > "$FIXTURE.tmp"
    ;;
  PATCH:*)
    [[ "$(jq -c .)" == '{"state":"closed","state_reason":"completed"}' ]]
    jq --arg n "$number" '.issues[$n] += {state:"closed",state_reason:"completed"}' "$FIXTURE" > "$FIXTURE.tmp"
    ;;
  *) echo "unexpected request $method $path" >&2; exit 1 ;;
esac
if [[ "$method" != GET ]]; then
  echo "$method $path" >> "$MUTATIONS"
  mv "$FIXTURE.tmp" "$FIXTURE"
fi
MOCK
chmod +x "$TMP/gh"

reset_fixture() {
  : > "$MUTATIONS"
  jq -n '{
    issues: {
      "1": {number:1, state:"closed",state_reason:"completed",
           labels:[{name:"state:review"},{name:"state:todo"},{name:"bug"}]},
      "2": {number:2, state:"closed",state_reason:"completed",labels:[{name:"state:done"}]},
      "3": {number:3, state:"open",state_reason:null,labels:[{name:"epic"},{name:"state:todo"}]}
    },
    parents: {"1":{number:3,repository:{nameWithOwner:"acme/demo"}}},
    children: {"3":[1,2]}
  }
  | .issues[] += {repository_url:"https://api.github.com/repos/acme/demo",
                  body:"",updated_at:"2026-07-22T12:00:00Z"}' > "$FIXTURE"
}
edit() {
  jq "$1" "$FIXTURE" > "$FIXTURE.tmp"
  mv "$FIXTURE.tmp" "$FIXTURE"
}
run() { "$ROOT/core/scripts/reconcile-issue.sh" --repo acme/demo --issue "${1:-1}"; }
assert_json() { jq -e "$1" "$FIXTURE" >/dev/null; }
assert_epic_open() {
  assert_json '.issues["3"].state == "open"'
  ! grep -q '^PATCH' "$MUTATIONS"
}

reset_fixture
# GitHub returned MERGED for dogfood #48 even with includeClosedPrs: false.
edit '.references["1"] = {totalCount:1,nodes:[{state:"MERGED"}]}'
run
assert_json 'all(.issues[]; .state == "closed" and .state_reason == "completed")
  and all(.issues[]; [.labels[].name | select(startswith("state:"))] == ["state:done"])
  and ([.issues["1"].labels[].name] | index("bug") and index("concurrent:annotation"))'
: > "$MUTATIONS"
run
[[ ! -s "$MUTATIONS" ]]

reset_fixture
edit '.issues["1"].labels = ([ "human:pending", "review:approved", "merge:human" ] | map({name:.}))'
run
assert_json '[.issues["1"].labels[].name] |
  index("human:pending") and index("review:approved") and index("merge:human") and index("state:done")'
assert_epic_open

for reason in not_planned duplicate; do
  reset_fixture
  edit ".issues[\"1\"].state_reason = \"$reason\" | del(.parents[\"1\"])"
  run
  [[ ! -s "$MUTATIONS" ]]
done

for change in \
    '.issues["2"].state = "open"' \
    '.issues["2"].state_reason = "not_planned"' \
    '.issues["2"].state_reason = "duplicate"' \
    '.issues["2"].labels += [{name:"human:pending"}]' \
    '.issues["2"].labels += [{name:"state:review"}]' \
    '.issues["3"].labels += [{name:"state:blocked"}]' \
    '.issues["3"].labels += [{name:"review:approved"}]' \
    '.issues["3"].labels += [{name:"human:pending"}]' \
    '.active["3"] = 1' \
    '.references["1"] = {totalCount:2,nodes:[{state:"MERGED"},{state:"OPEN"}]}' \
    '.references["2"] = {totalCount:2,nodes:[{state:"MERGED"}]}' \
    '.timeline["2"] = [{event:"cross-referenced",source:{issue:{pull_request:{},state:"open"}}}]' \
    '.comments["3"] = [{body:"<!-- relentless:plan -->\n- [ ] pending", created_at:"2026-07-22"}]' \
    '.issues["3"].body = "- [ ] Pending"' \
    '.parents["1"].repository.nameWithOwner = "acme/other"' \
    '.issues["2"].repository_url = "https://api.github.com/repos/acme/other"' \
    '.children["3"] = []' \
    '.children["3"] = [2]' \
    '.issues["3"].labels = [{name:"state:todo"}] | .issues["3"].title = "Epic: title is not authority"'; do
  reset_fixture
  edit "$change"
  run
  assert_epic_open
done

reset_fixture
edit '.parents["3"] = {number:4, repository:{nameWithOwner:"acme/demo"}}
  | .issues["4"] = (.issues["3"] + {number:4})
  | .children["4"] = [3]
  | .issues["2"].state_reason = "not_planned"'
output="$(run 3)"
[[ "$output" == *"left acme/demo#3 open"* && "$output" == *"closed as completed"* ]]
assert_epic_open
assert_json '.issues["4"].state == "open"'
if "$ROOT/core/scripts/reconcile-issue.sh" --repo acme/demo --issue 3 --force; then
  echo "expected --force to be rejected" >&2
  exit 1
fi
[[ ! -s "$MUTATIONS" ]]

reset_fixture
if REOPEN_CHILD=1 run; then
  echo "expected concurrent child reopening to interrupt closure" >&2
  exit 1
fi
assert_epic_open

reset_fixture
if RELENTLESS_ROLE=reviewer run; then
  echo "reviewer was allowed to reconcile" >&2
  exit 1
fi
[[ ! -s "$MUTATIONS" ]]
close_epic() { "$ROOT/core/scripts/close-epic.sh" --repo acme/demo --epic "$@"; }

reset_fixture
edit '.issues["1"].labels = [{name:"state:done"}]'
close_epic 3
assert_json '.issues["3"].state == "closed" and .issues["3"].state_reason == "completed"'

reset_fixture
if close_epic 3 >"$TMP/output" 2>&1; then
  echo "expected close-epic to refuse a child still in review" >&2
  exit 1
fi
grep -q 'left acme/demo#3 open' "$TMP/output"
assert_epic_open

if close_epic 1 >"$TMP/output" 2>&1 || close_epic 3 --force >"$TMP/force-output" 2>&1; then
  echo "expected close-epic to reject a non-epic and --force" >&2
  exit 1
fi
grep -q 'is not an issue labeled epic' "$TMP/output"
grep -q -- '--force is unsupported' "$TMP/force-output"
[[ ! -s "$MUTATIONS" ]]

echo "reconcile issue tests passed"
