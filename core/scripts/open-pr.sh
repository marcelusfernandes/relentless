#!/usr/bin/env bash
# open-pr.sh — open a pull request, or return the open one that already exists
# for this head or issue. A second open does not create a duplicate.
# When the issue number is known (the <type>/<n>-<slug> branch, or --issue),
# the body includes `Closes #n` if that line is not already there.
#
# Usage:
#   open-pr.sh --repo OWNER/NAME --head BRANCH --title TEXT [--issue N]
#              [--base BRANCH] [--body TEXT | --body-file PATH]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/linked-work.sh
source "${SCRIPT_DIR}/lib/linked-work.sh"

REPO="" HEAD="" TITLE="" BASE="" ISSUE="" BODY="" BODY_FILE=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") --repo OWNER/NAME --head BRANCH [--title TEXT]
       [--issue N] [--base BRANCH] [--body TEXT | --body-file PATH]

--title is required to create a new pull request. It is optional for reuse.
Prints the pull request URL. When an open pull request already exists for the
head, or for the issue, prints "existing" and that URL instead of creating one.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --head) HEAD="${2:-}"; shift 2 ;;
    --title) TITLE="${2:-}"; shift 2 ;;
    --base) BASE="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --body) BODY="${2:-}"; shift 2 ;;
    --body-file) BODY_FILE="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown: $1" >&2; usage; exit 2 ;;
  esac
done

[[ -n "$REPO" && -n "$HEAD" ]] || { usage; exit 2; }
if [[ -n "$ISSUE" && ! "$ISSUE" =~ ^[0-9]+$ ]]; then
  die "issue must be a number"
fi
if [[ -n "$BODY" && -n "$BODY_FILE" ]]; then
  echo "error: pass --body or --body-file, not both" >&2
  exit 2
fi

branch_issue=""
if branch_issue="$(issue_number_from_branch "$HEAD")"; then
  :
else
  branch_issue=""
fi
if [[ -n "$ISSUE" && -n "$branch_issue" && "$ISSUE" != "$branch_issue" ]]; then
  echo "error: branch ${HEAD} carries issue #${branch_issue}, not #${ISSUE}" >&2
  exit 2
fi
if [[ -z "$ISSUE" ]]; then
  ISSUE="$branch_issue"
fi

print_existing() {
  local found="$1" url
  url="$(printf '%s' "$found" | jq -r '.url')"
  [[ -n "$url" && "$url" != "null" ]] || die "existing pull request has no url"
  printf 'existing\n%s\n' "$url"
}

found="$(existing_open_pr_json "$REPO" "$HEAD" "$ISSUE")"
if [[ -n "$found" ]]; then
  print_existing "$found"
  exit 0
fi

[[ -n "$TITLE" ]] || die "need --title to open a pull request"
if [[ -z "$BASE" ]]; then
  cfg="$(resolve_config "" || true)"  # intentional fail-soft: no config means base main
  if [[ -n "${cfg:-}" && -f "$cfg" ]]; then
    BASE="$(jq -r '.base // "main"' "$cfg")"
  else
    BASE="main"
  fi
fi
if [[ -n "$BODY_FILE" ]]; then
  [[ -f "$BODY_FILE" ]] || die "body file not found: $BODY_FILE"
  BODY="$(cat "$BODY_FILE")"
fi
if [[ -n "$ISSUE" ]]; then
  BODY="$(body_with_closes "$BODY" "$ISSUE")"
fi

body_file="$(mktemp)"
err_file="$(mktemp)"
cleanup() { rm -f "$body_file" "$err_file"; }
trap cleanup EXIT
printf '%s\n' "$BODY" >"$body_file"

set +e
url="$(gh pr create --repo "$REPO" --head "$HEAD" --base "$BASE" --title "$TITLE" --body-file "$body_file" 2>"$err_file")"
rc=$?
set -e
if [[ "$rc" -ne 0 ]]; then
  # intentional fail-soft: a failed lookup still reports the create error below
  found="$(existing_open_pr_json "$REPO" "$HEAD" "$ISSUE" || true)"
  if [[ -n "$found" ]]; then
    print_existing "$found"
    exit 0
  fi
  cat "$err_file" >&2
  exit "$rc"
fi
url="${url//$'\r'/}"
url="${url//$'\n'/}"
printf '%s\n' "$url"
