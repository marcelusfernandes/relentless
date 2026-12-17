#!/usr/bin/env bash
# ready-issues.sh — list open state:todo issues ready to start.
# Excludes epics, human:pending issues, issues with other state:* labels, and issues with open Blocked by: dependencies.
set -euo pipefail

REPO=""
JSON_OUT=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME [--json]
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --json) JSON_OUT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; usage; exit 2 ;;
  esac
done

if [[ -z "$REPO" ]]; then
  usage; exit 2
fi

ISSUES_JSON="$(gh api "repos/${REPO}/issues?state=open&per_page=100")"

ISSUES_DATA="$ISSUES_JSON" JSON_MODE="$JSON_OUT" REPO_NAME="$REPO" \
  python3 <<'PY'
import json, os, re, subprocess

issues = json.loads(os.environ["ISSUES_DATA"])
json_mode = os.environ["JSON_MODE"] == "1"
repo = os.environ["REPO_NAME"]

MAX_BODY_CHARS = 70_000
MAX_BLOCKERS = 20
BLOCKED_BY_LINE_RE = re.compile(
    r"^[ \t]*(?:[-*][ \t]+)?(?:\*\*)?(?:dependencies:[ \t]*)?blocked[ \t]+by(?:\*\*)?[ \t]*:(?P<rest>.*)$",
    re.IGNORECASE,
)
ISSUE_REF_RE = re.compile(r"(?<![\w/#])#(\d{1,10})(?!\w)")
FENCE_RE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")


def parse_blocked_by(body, self_number):
    if not isinstance(body, str) or body == "":
        return [], True
    complete = len(body) <= MAX_BODY_CHARS
    numbers = []
    fence = None
    for line in body[:MAX_BODY_CHARS].splitlines():
        marker = FENCE_RE.match(line)
        if fence is not None:
            if (
                marker is not None
                and marker.group(1)[0] == fence[0]
                and len(marker.group(1)) >= fence[1]
                and marker.group(2).strip() == ""
            ):
                fence = None
            continue
        if marker is not None:
            if not (marker.group(1)[0] == "`" and "`" in marker.group(2)):
                fence = (marker.group(1)[0], len(marker.group(1)))
                continue
        match = BLOCKED_BY_LINE_RE.match(line)
        if match is None:
            continue
        for ref in ISSUE_REF_RE.findall(match.group("rest")):
            num = int(ref)
            if num <= 0 or num == self_number or num in numbers:
                continue
            if len(numbers) >= MAX_BLOCKERS:
                return numbers, False
            numbers.append(num)
    return numbers, complete


open_states = {}
for item in issues if isinstance(issues, list) else []:
    if isinstance(item, dict) and "pull_request" not in item and "number" in item:
        open_states[int(item["number"])] = item.get("state") or "open"

state_cache = dict(open_states)


def is_closed(dep_num: int) -> bool:
    if dep_num in state_cache:
        return state_cache[dep_num] == "closed"
    proc = subprocess.run(
        ["gh", "api", f"repos/{repo}/issues/{dep_num}"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        # Fail closed when a dependency cannot be read.
        state_cache[dep_num] = "unknown"
        return False
    try:
        data = json.loads(proc.stdout)
        state = data.get("state") or "unknown"
    except Exception:
        state = "unknown"
    state_cache[dep_num] = state
    return state == "closed"


ready = []
for issue in issues if isinstance(issues, list) else []:
    if not isinstance(issue, dict) or "pull_request" in issue:
        continue
    labels = sorted(
        {
            (l.get("name") or "")
            for l in (issue.get("labels") or [])
            if isinstance(l, dict) and l.get("name")
        }
    )
    label_set = set(labels)
    state_labels = {l for l in label_set if l.startswith("state:")}
    if state_labels != {"state:todo"}:
        continue
    if "human:pending" in label_set or "epic" in label_set:
        continue
    num = int(issue["number"])
    blockers, complete = parse_blocked_by(issue.get("body") or "", num)
    if not complete:
        continue
    if any(not is_closed(dep) for dep in blockers):
        continue
    ready.append(
        {
            "number": num,
            "title": issue.get("title") or "",
            "labels": labels,
        }
    )

ready.sort(key=lambda item: item["number"])

if json_mode:
    print(json.dumps(ready))
else:
    for item in ready:
        print(f"#{item['number']}\t{item['title']}")
PY
