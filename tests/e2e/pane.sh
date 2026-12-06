#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

COLS="${COLS:-150}"
ROWS="${ROWS:-36}"
SHOTS="${SHOTS:-}"
SCREEN="claude-accounts-pane"

capture() { tmux -L "$SCREEN" capture-pane -p -t tbx; }
send() { tmux -L "$SCREEN" send-keys -t tbx "$@"; }
shot() {
  [ -n "$SHOTS" ] || return 0
  mkdir -p "$SHOTS"
  tmux -L "$SCREEN" capture-pane -e -p -t tbx >"$SHOTS/$1.ans"
}
wait_for() {
  local pattern="$1" what="$2" tries="${3:-75}"
  for _ in $(seq "$tries"); do
    if capture | grep -Eq -- "$pattern"; then return 0; fi
    sleep 0.2
  done
  die "$what"
}
never() { if capture | grep -Eq -- "$1"; then die "$2"; fi; }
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
  local spot x y events=""
  spot="$(at "$1")"
  [ -n "$spot" ] || die "nothing on screen matches '$1' to click"
  read -r x y <<<"$spot"
  for _ in $(seq "${2:-1}"); do events="$events"$'\e'"[<0;$x;${y}M"$'\e'"[<0;$x;${y}m"; done
  send -l "$events"
}
wheel() {
  local spot x y
  spot="$(at "$1")"
  [ -n "$spot" ] || die "nothing on screen matches '$1' to scroll over"
  read -r x y <<<"$spot"
  send -l $'\e'"[<$2;$x;${y}M"
}

log "a Fleet with three mock accounts: default, work and a logged-out team"
fleet_init
mock_login "$HOME/.claude" max
for name in work team; do "$HERE/bin/claude-accounts" add "$name" >/dev/null; done
mock_login "$HOME/.claude-work" pro
mock_quota "$HOME/.claude=34=59" "$HOME/.claude-work=82=91"
"$FLEET" up >"$ROOT/up.log" 2>&1 &
UP_PID=$!

log "the pane in a scratch interface"
UI_DIR="$("$THURBOX_CLI" mod dir | sed -n 's/^dir: //p')"
case "$UI_DIR" in "$ROOT"/*) ;; *) die "interface '$UI_DIR' is outside the sandbox" ;; esac
"$THURBOX_CLI" mod new seed >/dev/null
rm -f "$UI_DIR"/mods/*_seed.lua
ln -sfn "$HERE" "$UI_DIR/thurbox-claude-accounts"
WITH_MOD="${WITH_MOD:-1}"
if [ "$WITH_MOD" = 1 ]; then
  printf '\n[[mod]]\nsrc = "git+file://%s"\nfile = "thurbox-claude-accounts/plugins/77_claude_accounts.lua"\n' "$HERE" >>"$UI_DIR/mods.toml"
  "$THURBOX_CLI" mod check --text >"$ROOT/check.txt" 2>&1 || die "mod check failed: $(cat "$ROOT/check.txt")"
  grep -q 'claudeaccounts' "$ROOT/check.txt" || die "mod check did not load the pane: $(cat "$ROOT/check.txt")"
fi

WS="$ROOT/repo"
mkdir -p "$WS"
git -C "$WS" init -q -b main
git -C "$WS" -c user.name=demo -c user.email=demo@example.invalid commit -q --allow-empty -m init
"$FLEET" apply --create-only -f - >/dev/null <<JSON
{"apiVersion":"fleet/v1alpha1","kind":"Task","metadata":{"name":"fix-login","labels":{"thurbox.dev/name":"fix-login"}},
 "spec":{"harness":"claude","host":"local","workspace":["file://$WS"],"dispatch":true}}
JSON

log "launching thurbox (${COLS}x${ROWS})"
tmux -L "$SCREEN" new-session -d -s tbx -x "$COLS" -y "$ROWS" "env PATH='$PATH' FLEET_CONFIG='$FLEET_CONFIG' '$THURBOX'"
wait_for 'fix-login' "thurbox does not list the session" 150
CONV="$(wait_conversation fix-login)"
wait_task fix-login status.agentState idle "fix-login never went idle"
sleep 1
shot 01-sessions

if [ "$WITH_MOD" != 1 ]; then
  send C-p
  sleep 0.5
  send -l "account"
  sleep 1
  never 'Claude accounts' "the palette offers Claude accounts without the mod"
  shot 02-palette
  log "PASS (before: no accounts pane)"
  exit 0
fi

log "Alt+A opens the accounts, each with its login, plan, quota and sessions"
send M-a
wait_for 'Claude accounts' "Alt+A did not open the pane"
wait_for 'default +max +● logged in' "no default row with its plan and login" 150
wait_for 'work +pro +● logged in' "no work row"
wait_for 'team +- +○ logged out' "no logged-out team row"
wait_for 'Session fix-login · on default' "the header does not name the session's account"
wait_for '34%' "the default account's 5h quota is not drawn"
wait_for '1 session ' "the default account does not count its session"
never 'mock@example.invalid' "an email is on screen"
shot 03-accounts

log "the mouse: a click selects a row, the wheel moves the selection"
click 'team +-'
sleep 0.4
send p
wait_for '★ team' "a click on team did not select it" 100
wheel 'team +-' 65
sleep 0.4
send p
wait_for '★ work' "the wheel did not move the selection to work" 100

log "m moves fix-login to work after a confirmation"
send m
wait_for 'Move fix-login from default to work\?' "m did not ask to confirm the move"
shot 04-confirm
send y
wait_for 'moving fix-login to work' "the move did not start" 50
wait_for 'moved: fix-login now runs on work as fix-login-work' "the move did not finish" 600
[ "$(task_field fix-login-work status.conversation)" = "$CONV" ] || die "fix-login-work did not resume $CONV"
wait_for 'fix-login \(moved\)' "the original is not shown as moved" 150
wait_for 'Session fix-login · on work' "the moved session is not selected" 150
shot 05-moved

log "a adds an account"
send a
wait_for 'New account name' "a did not ask for a name"
send -l "review"
send Enter
wait_for 'added review' "the account was not added" 100
wait_for 'review +- +○ logged out' "no review row" 150
shot 06-added

log "a double-click starts a session on that account"
click 'work +pro' 2
wait_for 'work +pro .*2 sessions' "a double-click on work did not start a session on it" 300

log "esc closes the pane"
send Escape
sleep 0.5
never 'Claude accounts' "esc did not close the pane"

log "the palette opens it"
send C-p
sleep 0.5
send -l "Claude accounts: open"
sleep 0.5
send Enter
wait_for 'Claude accounts' "the palette did not open the pane"

log "PASS"
