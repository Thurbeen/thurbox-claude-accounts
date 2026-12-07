#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
found="$(git ls-files -- 'media/*' ':(icase)*.png' ':(icase)*.jpg' ':(icase)*.jpeg' ':(icase)*.gif' ':(icase)*.webp' ':(icase)*.avif' ':(icase)*.apng' ':(icase)*.mp4' ':(icase)*.webm' ':(icase)*.cast' ':(icase)*.ans')"
if [ -n "$found" ]; then
  printf 'captures belong in release assets, not in the repository:\n%s\n' "$found" >&2
  exit 1
fi
echo "no captures committed"
