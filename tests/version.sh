#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

tag="${1:?usage: tests/version.sh <tag being released>}"
manifest=$(git show "refs/tags/$tag:mod.toml")
version=$(awk '/^\[/ { exit } /^version *=/ { gsub(/^version *= *"|" *$/, ""); print }' <<<"$manifest")

if [ "$version" != "$tag" ]; then
  echo "FAIL: mod.toml at $tag says version = \"$version\": it must say \"$tag\"" >&2
  exit 1
fi
echo "mod.toml at $tag says version = \"$version\""
