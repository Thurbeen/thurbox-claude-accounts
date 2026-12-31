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
cd "$HERE/tests"
export PYTHONDONTWRITEBYTECODE=1
list_tests='import unittest
def walk(s):
    for t in s:
        yield from walk(t) if isinstance(t, unittest.TestSuite) else [t.id()]
print(*walk(unittest.defaultTestLoader.loadTestsFromName("test_helper")), sep="\n")'
python3 -c "$list_tests" |
  xargs -P 4 -I{} sh -c 'out=$(python3 -m unittest "$1" 2>&1) || { echo "$out"; exit 1; }; echo "ok $1"' _ {}
