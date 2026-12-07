#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
found="$(git ls-files -- 'media/*' '*.png' '*.jpg' '*.jpeg' '*.gif' '*.mp4' '*.webm' '*.cast' '*.ans')"
if [ -n "$found" ]; then
  printf 'captures belong in release assets, not in the repository:\n%s\n' "$found" >&2
  exit 1
fi
echo "no captures committed"
