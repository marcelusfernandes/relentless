#!/usr/bin/env bash
# clear-answered-pending.sh — remove an already answered human:pending when human:decided is newer.
# Never bare-removes human:pending without human:decided, and never touches human:decided.
set -euo pipefail

REPO=""
ISSUE=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME --issue N
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; usage; exit 2 ;;
  esac
done

if [[ -z "$REPO" || -z "$ISSUE" ]]; then
  usage; exit 2
fi

ISSUE_JSON="$(gh api "repos/${REPO}/issues/${ISSUE}")"
HAS_PENDING="$(jq -r '(.labels // [] | map(.name) | index("human:pending")) != null' <<<"$ISSUE_JSON")"
if [[ "$HAS_PENDING" != "true" ]]; then
  echo "No human:pending on ${REPO}#${ISSUE} (cleared=false)"
  exit 0
fi

HAS_DECIDED="$(jq -r '(.labels // [] | map(.name) | index("human:decided")) != null' <<<"$ISSUE_JSON")"
if [[ "$HAS_DECIDED" != "true" ]]; then
  echo "Keeping human:pending on ${REPO}#${ISSUE}: human:decided is not present (cleared=false)"
  exit 0
fi

EVENTS_JSON="$(gh api "repos/${REPO}/issues/${ISSUE}/events?per_page=100")"
SHOULD_CLEAR="$(EVENTS_DATA="$EVENTS_JSON" python3 <<'PY'
import json, os

events = json.loads(os.environ.get("EVENTS_DATA", "[]"))
if not isinstance(events, list):
    events = []

pending_at = ""
decided_at = ""
for ev in events:
    if not isinstance(ev, dict) or ev.get("event") != "labeled":
        continue
    name = (ev.get("label") or {}).get("name")
    ts = ev.get("created_at") or ""
    if not ts:
        continue
    if name == "human:pending" and ts > pending_at:
        pending_at = ts
    elif name == "human:decided" and ts > decided_at:
        decided_at = ts

if decided_at and (not pending_at or decided_at >= pending_at):
    print("yes")
else:
    print("no")
PY
)"

if [[ "$SHOULD_CLEAR" == "yes" ]]; then
  gh issue edit "$ISSUE" --repo "$REPO" --remove-label "human:pending" >/dev/null
  echo "Cleared answered human:pending on ${REPO}#${ISSUE} (cleared=true)"
else
  echo "Keeping human:pending on ${REPO}#${ISSUE}: newer than human:decided (cleared=false)"
fi
