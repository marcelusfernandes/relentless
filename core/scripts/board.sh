#!/usr/bin/env bash
# Keep the caller's checkout as the working directory for project detection.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if ! command -v python3 >/dev/null; then
  echo "Relentless board requires Python 3.9+ (python3 on PATH)." >&2
  exit 1
fi
exec python3 -EsB "$root/board/launch.py" "$@"
