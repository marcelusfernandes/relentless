#!/usr/bin/env bash
# Regression for relentless-cloud-dogfood#180. All GitHub operations use a local mock.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export MOCK_DIR="$TMP"
export PATH="$TMP:$PATH"
export RELENTLESS_ROLE=orchestrator
unset CLAUDE_AGENT

cat >"$TMP/gh" <<'PY'
#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys

root = Path(os.environ["MOCK_DIR"])
args = sys.argv[1:]
endpoint = "repos/mock/relentless-cloud-dogfood/issues/180"
issue_file = root / "issue.json"
mode = os.environ.get("MOCK_FAILURE", "")

def emit(name, default):
    file = root / name
    print(file.read_text() if file.exists() else default)

if args == ["api", endpoint]:
    if mode == "read":
        sys.exit(1)
    issue = json.loads(issue_file.read_text())
    if (root / "prs-read").exists():
        if mode == "late_pending":
            issue["labels"].append({"name": "human:pending"})
        if mode == "late_label":
            issue["labels"].append({"name": "new-context"})
        if mode == "late_timestamp":
            issue["updated_at"] = "2026-06-02T00:00:00Z"
        if mode == "late_state":
            issue.update(state="closed", state_reason="completed")
    print(json.dumps(issue))
elif args == ["api", endpoint, "--jq", "[.labels[].name]"]:
    print(json.dumps([label["name"] for label in json.loads(issue_file.read_text())["labels"]]))
elif args[:3] == ["api", "-X", "PATCH"] and args[3] == endpoint:
    labels = [{"name": arg.split("=", 1)[1]} for arg in args[4:] if arg.startswith("labels[]=")]
    issue = json.loads(issue_file.read_text())
    issue["labels"] = labels
    with (root / "writes").open("a") as log:
        print(json.dumps({"labels": labels}), file=log)
    issue_file.write_text(json.dumps(issue))
    print(json.dumps(issue))
elif args[:2] == ["api", "graphql"]:
    emit("links.json", '{"data":{"repository":{"issue":{"closedByPullRequestsReferences":{"totalCount":0}}}}}')
elif args == ["api", "--paginate", endpoint + "/sub_issues?per_page=100"]:
    emit("subs.json", "[]")
elif args == ["api", "--paginate", endpoint + "/comments?per_page=100"]:
    emit("comments.json", "[]")
elif args == ["api", "--paginate", endpoint + "/timeline?per_page=100"]:
    emit("timeline.json", "[]")
elif args == ["api", "--paginate", "repos/mock/relentless-cloud-dogfood/pulls?state=open&per_page=100"]:
    (root / "prs-read").touch()
    if mode == "prs":
        sys.exit(1)
    emit("prs.json", "[]")
elif args == ["api", "--method", "PATCH", endpoint, "--input", "-"]:
    patch = json.load(sys.stdin)
    with (root / "writes").open("a") as log:
        print(json.dumps(patch), file=log)
    if mode == "before_commit":
        sys.exit(1)
    issue = json.loads(issue_file.read_text())
    if "labels" in patch:
        patch["labels"] = [{"name": name} for name in patch["labels"]]
    if mode == "labels_only":
        patch.pop("state")
        patch.pop("state_reason")
    issue.update(patch)
    issue_file.write_text(json.dumps(issue))
    if mode == "lost_response":
        sys.exit(1)
    print(json.dumps(issue))
else:
    print(f"unexpected gh invocation: {args}", file=sys.stderr)
    sys.exit(90)
PY
chmod +x "$TMP/gh"

complete() {
  bash "$ROOT/core/scripts/complete-issue.sh" --repo mock/relentless-cloud-dogfood --issue 180
}

label_done() {
  bash "$ROOT/core/scripts/set-state.sh" --repo mock/relentless-cloud-dogfood --issue 180 --state "$1"
}

seed() {
  local state="$1" reason="$2"
  shift 2
  rm -f "$TMP/"*.json "$TMP/prs-read"
  : >"$TMP/writes"
  jq -n --arg state "$state" --arg reason "$reason" --args '
    {number: 180, state: $state, state_reason: $reason, updated_at: "2026-06-01T00:00:00Z", labels: ($ARGS.positional | map({name:.}))}
  ' -- "$@" >"$TMP/issue.json"
}

expect_completed() {
  jq -e --args '
    .state == "closed" and .state_reason == "completed"
    and ([.labels[].name] | sort) == ($ARGS.positional | sort)
  ' -- state:done documentation human:decided merge:human <"$TMP/issue.json" >/dev/null
}

expect_refusal() {
  local message="$1"
  if complete >"$TMP/output" 2>&1; then
    echo "expected refusal containing: $message" >&2
    exit 1
  fi
  grep -Fq "$message" "$TMP/output" || { cat "$TMP/output" >&2; return 1; }
  [[ ! -s "$TMP/writes" ]]
}

# #180 already had state:done and a decision. Recovery closes the GitHub issue,
# preserves unrelated labels and performs no second write on repeat.
seed open "" state:done documentation human:decided merge:human
complete
expect_completed
jq -e 'has("labels") | not' "$TMP/writes" >/dev/null
complete
expect_completed
[[ "$(wc -l <"$TMP/writes")" -eq 1 ]]

# Normal completion and partial completion in either direction are repairable.
seed open "" state:todo documentation human:decided merge:human
if MOCK_FAILURE=labels_only complete; then
  exit 1
fi
jq -e '.state == "open" and any(.labels[]; .name == "state:done")' "$TMP/issue.json" >/dev/null
complete
expect_completed
[[ "$(wc -l <"$TMP/writes")" -eq 2 ]]

seed closed completed state:in-progress documentation human:decided merge:human
complete
expect_completed
jq -se 'length == 1 and (.[0] | has("state") | not)' "$TMP/writes" >/dev/null

seed open "" state:todo documentation human:decided merge:human
if MOCK_FAILURE=before_commit complete; then
  exit 1
fi
jq -e '.state == "open" and any(.labels[]; .name == "state:todo")' "$TMP/issue.json" >/dev/null
MOCK_FAILURE=lost_response complete
expect_completed

seed open "" state:done human:pending human:decided
expect_refusal "a human decision is still pending"
seed open "" state:todo
MOCK_FAILURE=late_pending expect_refusal "a human decision is still pending"
for change in late_label late_timestamp late_state; do
  seed open "" state:todo
  MOCK_FAILURE="$change" expect_refusal "the issue changed while checking its linked work; retry"
done
seed open "" state:todo epic
expect_refusal "use close-epic.sh"
seed open "" state:review
expect_refusal "pull request review flow"
seed open "" state:in-progress review:approved
expect_refusal "pull request review flow"
seed closed not_planned state:done
expect_refusal "existing closure reason"
seed open "" state:todo
jq '.pull_request = {}' "$TMP/issue.json" >"$TMP/pr"
mv "$TMP/pr" "$TMP/issue.json"
expect_refusal "the target is a pull request"

seed open "" state:todo
printf '%s\n' '[{"state":"closed","labels":[]}]' '[{"state":"open","labels":[]}]' >"$TMP/subs.json"
expect_refusal "sub-issues are open"
seed open "" state:todo
printf '%s\n' '[{"state":"closed","labels":[{"name":"human:pending"},{"name":"human:decided"}]}]' >"$TMP/subs.json"
expect_refusal "a sub-issue still has a pending human decision"
seed open "" state:todo
printf '%s\n' '[{"created_at":"2026-06-02","body":"<!-- relentless:plan -->\n- [ ] Decide next action"}]' >"$TMP/comments.json"
expect_refusal "the recorded plan has unchecked items"
seed open "" state:todo
printf '%s\n' '{"data":{"repository":{"issue":{"closedByPullRequestsReferences":{"totalCount":1}}}}}' >"$TMP/links.json"
expect_refusal "a pull request is linked in GitHub"
seed open "" state:todo
printf '%s\n' '[{"event":"cross-referenced","source":{"issue":{"pull_request":{},"state":"open"}}}]' >"$TMP/timeline.json"
expect_refusal "a linked pull request is active"
seed open "" state:todo
printf '%s\n' '[]' '[{"head":{"ref":"enhancement/180-issue"},"body":null}]' >"$TMP/prs.json"
expect_refusal "a linked pull request is active"
seed open "" state:todo
printf '%s\n' '[{"head":{"ref":"relentless/issue-180-work"},"body":null}]' >"$TMP/prs.json"
expect_refusal "a linked pull request is active"
seed open "" state:todo
printf '%s\n' '[{"head":{"ref":"arbitrary"},"body":"Fixes mock/relentless-cloud-dogfood#180"}]' >"$TMP/prs.json"
expect_refusal "a linked pull request is active"
seed open "" state:todo
MOCK_FAILURE='prs' expect_refusal "could not read open pull requests"
MOCK_FAILURE='read' expect_refusal "could not read mock/relentless-cloud-dogfood#180"
RELENTLESS_ROLE=implementer expect_refusal "only the orchestrator"

# Unrelated open PRs and historical links and children do not block completion.
seed open "" state:todo documentation human:decided merge:human
printf '%s\n' '[{"head":{"ref":"enhancement/1800-other"},"body":"Closes elsewhere/repo#180; closes #1800"}]' >"$TMP/prs.json"
printf '%s\n' '[{"event":"cross-referenced","source":{"issue":{"pull_request":{},"state":"closed"}}}]' >"$TMP/timeline.json"
printf '%s\n' '[{"state":"closed","labels":[{"name":"human:decided"}]}]' >"$TMP/subs.json"
printf '%s\n' '[{"created_at":"2026-06-01","body":"<!-- relentless:plan -->\n- [ ] Record decision"}]' \
  '[{"created_at":"2026-06-02","body":"<!-- relentless:plan -->\n- [x] Record decision"}]' >"$TMP/comments.json"
complete
expect_completed
# The label-only entry point requires completed GitHub closure.
seed open "" state:todo documentation human:decided merge:human
for requested_state in "done" "state:done"; do
  if label_done "$requested_state" >"$TMP/output" 2>&1; then
    exit 1
  fi
  grep -Fq 'run complete-issue.sh' "$TMP/output"
  [[ ! -s "$TMP/writes" ]]
done

if MOCK_FAILURE="read" label_done "done" >"$TMP/output" 2>&1; then
  exit 1
fi
grep -Fq 'could not read' "$TMP/output"
[[ ! -s "$TMP/writes" ]]

seed closed not_planned state:todo documentation human:decided merge:human
if label_done "done" >"$TMP/output" 2>&1; then
  exit 1
fi
grep -Fq 'requires an issue closed as completed' "$TMP/output"
[[ ! -s "$TMP/writes" ]]

seed closed completed state:todo documentation human:decided merge:human
label_done "done"
expect_completed
jq -se 'length == 1 and (.[0] | keys) == ["labels"]' "$TMP/writes" >/dev/null

echo "No-code completion regression passed"
