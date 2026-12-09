#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$REPO/media}"
for tool in agg magick python3; do
  command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 2; }
done

FRAMES="$(mktemp -d)"
trap 'rm -rf "$FRAMES"' EXIT
THEME=doom COLS=150 ROWS=36 SHOTS="$FRAMES/after" "$REPO/tests/e2e/pane.sh"
THEME=doom COLS=150 ROWS=36 SHOTS="$FRAMES/before" WITH_MOD=0 "$REPO/tests/e2e/pane.sh"

render() {
  local ans="$1" png="$2"
  python3 - "$ans" "$FRAMES/frame.cast" <<'PY'
import json, sys
ans, cast = sys.argv[1:]
text = open(ans, encoding="utf-8").read().rstrip("\n").replace("\n", "\r\n")
with open(cast, "w") as f:
    f.write(json.dumps({"version": 2, "width": 150, "height": 36}) + "\n")
    f.write(json.dumps([0.0, "o", "\x1b[H\x1b[2J" + text]) + "\n")
PY
  agg --last-frame-duration 1 --font-size 14 "$FRAMES/frame.cast" "$FRAMES/frame.gif" >/dev/null
  magick "$FRAMES/frame.gif[0]" "$png"
}

mkdir -p "$OUT"
render "$FRAMES/before/01-sessions.ans" "$OUT/before-sessions.png"
render "$FRAMES/before/02-palette.ans" "$OUT/before-palette.png"
STILLS=()
for frame in 03-accounts 04-pick 05-confirm 06-moved 07-add; do
  render "$FRAMES/after/$frame.ans" "$OUT/after-${frame#*-}.png"
  STILLS+=("$OUT/after-${frame#*-}.png")
done
magick -delay 250 -loop 0 "${STILLS[@]}" -layers optimize "$OUT/demo.gif"
echo "wrote $OUT"
