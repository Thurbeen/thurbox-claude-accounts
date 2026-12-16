#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

COLS="${COLS:-150}"
ROWS="${ROWS:-36}"
SCREEN="claude-accounts-list"

capture() { tmux -L "$SCREEN" capture-pane -p -t tbx; }
at() {
  capture | python3 -c '
import re, sys
for y, line in enumerate(sys.stdin.read().split("\n"), start=1):
    m = re.search(sys.argv[1], line)
    if m:
        print(m.start() + 1, y)
        break
' "$1"
}
click() {
  local spot x y
  spot="$(at "$1")"
  [ -n "$spot" ] || die "nothing on screen matches '$1' to click"
  read -r x y <<<"$spot"
  tmux -L "$SCREEN" send-keys -t tbx -l $'\e'"[<0;$x;${y}M"$'\e'"[<0;$x;${y}m"
}
wait_for() {
  local pattern="$1" what="$2" tries="${3:-75}"
  for _ in $(seq "$tries"); do
    if capture | grep -E -- "$pattern" >/dev/null; then return 0; fi
    sleep 0.2
  done
  die "$what"
}

log "a Fleet with default, work and a long-named account, one session on each"
fleet_init
mkdir -p "$XDG_CONFIG_HOME/thurbox-claude-accounts"
printf '[accounts.work]\nlabel = "wk"\n' >"$XDG_CONFIG_HOME/thurbox-claude-accounts/config.toml"
mock_login "$HOME/.claude" max
for name in work client-acme-production; do "$HERE/bin/claude-accounts" add "$name" >/dev/null; mock_login "$HOME/.claude-$name" pro; done
mock_usage "$HOME/.claude=34=59" "$HOME/.claude-work=82=91" "$HOME/.claude-client-acme-production=50=50"
"$FLEET" up >"$ROOT/up.log" 2>&1 &
UP_PID=$!

UI_DIR="$("$THURBOX_CLI" mod dir | sed -n 's/^dir: //p')"
case "$UI_DIR" in "$ROOT"/*) ;; *) die "interface '$UI_DIR' is outside the sandbox" ;; esac
"$THURBOX_CLI" mod new seed >/dev/null
rm -f "$UI_DIR"/mods/*_seed.lua
ln -sfn "$HERE" "$UI_DIR/thurbox-claude-accounts"
printf '\n[[mod]]\nsrc = "git+file://%s"\nfile = "thurbox-claude-accounts/plugins/77_claude_accounts.lua"\n' "$HERE" >>"$UI_DIR/mods.toml"
"$THURBOX_CLI" mod check --text >"$ROOT/check.txt" 2>&1 || die "mod check failed: $(cat "$ROOT/check.txt")"

WS="$ROOT/repo"
mkdir -p "$WS"
git -C "$WS" init -q -b main
git -C "$WS" -c user.name=demo -c user.email=demo@example.invalid commit -q --allow-empty -m init
for pair in alpha:claude beta:claude-work gamma:claude-client-acme-production; do
  "$FLEET" apply --create-only -f - >/dev/null <<JSON
{"apiVersion":"fleet/v1alpha1","kind":"Task","metadata":{"name":"${pair%%:*}","labels":{"thurbox.dev/name":"${pair%%:*}"}},
 "spec":{"harness":"${pair##*:}","host":"local","workspace":["file://$WS"],"dispatch":true}}
JSON
done

log "launching thurbox (${COLS}x${ROWS})"
tmux -L "$SCREEN" new-session -d -s tbx -x "$COLS" -y "$ROWS" "env PATH='$PATH' FLEET_CONFIG='$FLEET_CONFIG' '$THURBOX'"
wait_for 'gamma' "thurbox does not list the third session" 150
sleep 3
capture >"$ROOT/list.txt"
cat "$ROOT/list.txt"

grep -E -- 'alpha ' "$ROOT/list.txt" | grep -q '◆' && die "the default account's row carries a marker"
grep -E -- 'beta .*◆wk' "$ROOT/list.txt" >/dev/null || die "the work row does not carry its configured label"
grep -E -- 'gamma .*◆cap' "$ROOT/list.txt" >/dev/null || die "the long-named account's row does not carry its derived label"
grep -E -- '◆(default|work|client)' "$ROOT/list.txt" >/dev/null && die "a row carries a full account name"

log "the pane keeps the full name where details are shown"
click 'gamma'
sleep 0.5
tmux -L "$SCREEN" send-keys -t tbx M-a
wait_for '▸ gamma runs on client-acme-production ◆cap' "the header does not name the full account and its label"
log "PASS"
