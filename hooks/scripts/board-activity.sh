#!/usr/bin/env bash
# Keep the common path cheap, including in projects that never use the board.
set -eu
shopt -s nullglob
pending=("${TMPDIR:-/tmp}/relentless-board-$UID"/*.pending)
[[ ${#pending[@]} -gt 0 ]] || exit 0
command -v python3 >/dev/null || exit 0
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec python3 -EsB "$root/core/board/board_events.py"
