#!/usr/bin/env bash
# record-plan.sh — comment a plan checklist on an issue.
# A later run reads it back with list-linked-work.sh. Posting the same
# checklist again does not add another comment.
#
# Usage:
#   record-plan.sh --repo OWNER/NAME --issue N --item TEXT [--item TEXT ...]
#   record-plan.sh --repo OWNER/NAME --issue N --body-file PATH
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/linked-work.sh
source "${SCRIPT_DIR}/lib/linked-work.sh"

REPO="" ISSUE="" BODY_FILE=""
ITEMS=()

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME --issue N (--item TEXT ... | --body-file PATH)

Writes a <!-- relentless:plan --> checklist comment. A line that is already
"- [ ] text" or "- [x] text" is kept. Any other non-empty line becomes an
unchecked item. The same checklist does not post a second comment.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --item) ITEMS+=("${2:-}"); shift 2 ;;
    --body-file) BODY_FILE="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown: $1" >&2; usage; exit 2 ;;
  esac
done

[[ -n "$REPO" && -n "$ISSUE" ]] || { usage; exit 2; }
[[ "$ISSUE" =~ ^[0-9]+$ ]] || die "issue must be a number"
if [[ -n "$BODY_FILE" && ${#ITEMS[@]} -gt 0 ]]; then
  echo "error: pass --item or --body-file, not both" >&2
  exit 2
fi
if [[ -z "$BODY_FILE" && ${#ITEMS[@]} -eq 0 ]]; then
  usage
  exit 2
fi

wanted=""
append_plan_item() {
  local norm
  if ! norm="$(normalize_plan_line "$1")"; then
    return 0
  fi
  # command substitution strips the trailing newline
  norm="${norm%$'\n'}"
  if [[ -z "$wanted" ]]; then
    wanted="$norm"
  else
    wanted="${wanted}"$'\n'"${norm}"
  fi
}

if [[ -n "$BODY_FILE" ]]; then
  [[ -f "$BODY_FILE" ]] || die "body file not found: $BODY_FILE"
  while IFS= read -r line || [[ -n "$line" ]]; do
    append_plan_item "$line"
  done <"$BODY_FILE"
else
  for line in ${ITEMS[@]+"${ITEMS[@]}"}; do
    append_plan_item "$line"
  done
fi
[[ -n "$wanted" ]] || die "plan has no checklist items"

comments="$(gh api "repos/${REPO}/issues/${ISSUE}/comments?per_page=100")"
existing="$(extract_plan_lines "$comments")"
existing="${existing%$'\n'}"
if [[ -n "$existing" && "$existing" == "$wanted" ]]; then
  echo "ok: plan unchanged on #${ISSUE}"
  exit 0
fi

body_file="$(mktemp)"
cleanup() { rm -f "$body_file"; }
trap cleanup EXIT
{
  echo "## Plan"
  echo "<!-- relentless:plan -->"
  printf '%s\n' "$wanted"
} >"$body_file"

"${SCRIPT_DIR}/comment-agent.sh" --repo "$REPO" --issue "$ISSUE" --body-file "$body_file" >/dev/null
echo "ok: plan recorded on #${ISSUE}"
