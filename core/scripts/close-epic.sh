#!/usr/bin/env bash
# Close an epic after verifying completion of its native sub-issues.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

usage() { echo "Usage: $(basename "$0") --repo OWNER/NAME --epic N"; }

REPO="" EPIC=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; REPO="$2"; shift 2 ;;
    --epic) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; EPIC="$2"; shift 2 ;;
    --force) die "--force is unsupported; epic closure requires verified completion" ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ "$REPO" =~ ^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$ && "$EPIC" =~ ^[1-9][0-9]*$ ]] || { usage >&2; exit 2; }

endpoint="repos/${REPO}/issues/${EPIC}"
issue="$(gh api "$endpoint")" || die "could not read ${REPO}#${EPIC}"
jq -e --argjson epic "$EPIC" '
  .number == $epic and .pull_request == null and any(.labels[]; .name == "epic")
' <<<"$issue" >/dev/null || die "${REPO}#${EPIC} is not an issue labeled epic"

"${SCRIPT_DIR}/reconcile-issue.sh" --repo "$REPO" --issue "$EPIC" --local-only
issue="$(gh api "$endpoint")" || die "could not verify closure of ${REPO}#${EPIC}"
jq -e '
  .state == "closed" and .state_reason == "completed" and any(.labels[]; .name == "epic")
  and ([.labels[].name | select(startswith("state:"))] == ["state:done"])
' <<<"$issue" >/dev/null || die "could not confirm ${REPO}#${EPIC} closed as a completed epic with state:done"

if ! "${SCRIPT_DIR}/reconcile-issue.sh" --repo "$REPO" --issue "$EPIC"; then
  echo "warning: ${REPO}#${EPIC} is completed; parent reconciliation needs a retry" >&2
fi
