#!/usr/bin/env bash
# stalled-issues.sh — list stalled state:in-progress issues and suggest a decision request.
# Read-only: never writes issue state, labels, or comments.
set -euo pipefail

REPO=""
STALE_MINUTES=60
JSON_OUT=0
NOW_ISO=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME [--stale-minutes N] [--json] [--now ISO8601]
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --stale-minutes) STALE_MINUTES="${2:-}"; shift 2 ;;
    --json) JSON_OUT=1; shift ;;
    --now) NOW_ISO="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; usage; exit 2 ;;
  esac
done

if [[ -z "$REPO" ]]; then
  usage; exit 2
fi
if ! [[ "$STALE_MINUTES" =~ ^[0-9]+$ ]]; then
  echo "error: --stale-minutes must be a non-negative integer" >&2
  exit 2
fi

ISSUES_JSON="$(gh api "repos/${REPO}/issues?state=open&per_page=100")"
PULLS_JSON="$(gh api "repos/${REPO}/pulls?state=open&per_page=100")"

ISSUES_DATA="$ISSUES_JSON" PULLS_DATA="$PULLS_JSON" STALE_MIN="$STALE_MINUTES" JSON_MODE="$JSON_OUT" REPO_NAME="$REPO" NOW_STR="$NOW_ISO" \
  python3 <<'PY'
import datetime, json, os, re

issues = json.loads(os.environ["ISSUES_DATA"])
pulls = json.loads(os.environ["PULLS_DATA"])
stale_minutes = int(os.environ["STALE_MIN"])
json_mode = os.environ["JSON_MODE"] == "1"
repo = os.environ["REPO_NAME"]
now_str = os.environ.get("NOW_STR", "").strip()

def parse_ts(value: str) -> datetime.datetime:
    if value.endswith("Z"):
        value = value[:-1] + "+00:00"
    dt = datetime.datetime.fromisoformat(value)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.astimezone(datetime.timezone.utc)

now = parse_ts(now_str) if now_str else datetime.datetime.now(datetime.timezone.utc)

# Collect issue numbers referenced by open PRs (closing keyword or branch name carrying the issue number).
CLOSING_RE = re.compile(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+#(\d+)\b", re.IGNORECASE)
BRANCH_NUM_RE = re.compile(r"(?:^|/)(\d+)(?:-|$)")

pr_issues = set()
for pr in pulls if isinstance(pulls, list) else []:
    if not isinstance(pr, dict):
        continue
    body = pr.get("body") or ""
    for m in CLOSING_RE.finditer(body):
        pr_issues.add(int(m.group(1)))
    ref = ((pr.get("head") or {}).get("ref")) or ""
    for m in BRANCH_NUM_RE.finditer(ref):
        pr_issues.add(int(m.group(1)))

stalled = []
for issue in issues if isinstance(issues, list) else []:
    if not isinstance(issue, dict) or "pull_request" in issue:
        continue
    labels = {
        (l.get("name") or "")
        for l in (issue.get("labels") or [])
        if isinstance(l, dict)
    }
    state_labels = {l for l in labels if l.startswith("state:")}
    if state_labels != {"state:in-progress"}:
        continue
    if "human:pending" in labels or "epic" in labels:
        continue
    num = int(issue["number"])
    if num in pr_issues:
        continue
    updated = issue.get("updated_at") or ""
    if not updated:
        continue
    idle_seconds = (now - parse_ts(updated)).total_seconds()
    if idle_seconds < stale_minutes * 60:
        continue
    idle_minutes = int(idle_seconds // 60)
    stalled.append(
        {
            "number": num,
            "title": issue.get("title") or "",
            "updated_at": updated,
            "idle_minutes": idle_minutes,
            "suggested_action": "open_decision_request",
            "suggested_options": ["Continue", "Re-scope", "Close"],
        }
    )

stalled.sort(key=lambda item: item["number"])

if json_mode:
    print(json.dumps(stalled))
elif not stalled:
    print(f"No stalled state:in-progress issues in {repo}.")
else:
    for item in stalled:
        print(
            f"#{item['number']} ({item['idle_minutes']}m idle): {item['title']} "
            "— suggest opening a decision request (human:pending + state:blocked; options: Continue / Re-scope / Close)"
        )
PY
