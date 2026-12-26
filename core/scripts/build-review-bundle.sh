#!/usr/bin/env bash
# build-review-bundle.sh — write a reviewer-only bundle (issue AC + QA + diff excluding lockfiles and generated files).
# Usage: build-review-bundle.sh --repo OWNER/NAME --pr N --issue N --out PATH [--workdir PATH]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="" PR="" ISSUE="" OUT="review-bundle.md" WORKDIR="."
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --pr) PR="${2:-}"; shift 2 ;;
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --workdir) WORKDIR="${2:-}"; shift 2 ;;
    *) shift ;;
  esac
done
[[ -n "$REPO" && -n "$PR" && -n "$ISSUE" ]] || { echo "need --repo --pr --issue" >&2; exit 2; }

ISSUE_BODY="$(gh issue view "$ISSUE" --repo "$REPO" --json body,title -q '"# \(.title)\n\n\(.body)"')"
PR_DATA="$(gh pr view "$PR" --repo "$REPO" --json body,title,baseRefOid -q '.baseRefOid + "\n# PR: \(.title)\n\n\(.body)"')"
PR_BASE="${PR_DATA%%$'\n'*}"
PR_META="${PR_DATA#*$'\n'}"

TMP_BUNDLE="$(mktemp -d)"
trap 'rm -rf "$TMP_BUNDLE"' EXIT
gh pr diff "$PR" --repo "$REPO" >"$TMP_BUNDLE/raw.diff"
python3 "$SCRIPT_DIR/lib/filter-review-diff.py" "$TMP_BUNDLE/raw.diff" "$WORKDIR" "$PR_BASE" >"$TMP_BUNDLE/filtered.diff"

{
  echo "# Relentless review bundle (isolated inputs ONLY)"
  echo ""
  echo "Do not include implementer chat. Reviewer is read-only."
  echo ""
  echo "## Issue (acceptance criteria)"
  echo ""
  echo "$ISSUE_BODY"
  echo ""
  echo "## PR body (for QA / dogfood section only)"
  echo ""
  echo "$PR_META"
  echo ""
  echo "## Diff (lockfiles excluded, generated changes summarized)"
  echo ""
  echo '```diff'
  cat "$TMP_BUNDLE/filtered.diff"
  echo '```'
} >"$OUT"

echo "Wrote $OUT"
