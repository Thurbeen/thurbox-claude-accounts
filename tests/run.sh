#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
LUA="$(command -v lua5.4 || command -v lua)"
"$LUA" -v 2>&1 | grep "Lua 5.4" >/dev/null || { echo "Lua 5.4 not found" >&2; exit 1; }

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
ln -s "$HERE" "$ROOT/thurbox-claude-accounts"

"$HERE/tests/no-captures.sh"
LUA_PATH="$ROOT/?.lua" "$LUA" "$HERE/tests/unit.lua"
python3 -m unittest discover -s "$HERE/tests" -p 'test_*.py' 2>&1 | tail -3
