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
    if capture | grep -E -- "$pattern" >/dev/null; then return 0; fi
    sleep 0.2
  done
  die "$what"
}
wait_gone() {
  for _ in $(seq 75); do
    capture | grep -E -- "$1" >/dev/null || return 0
    sleep 0.2
  done
  die "$2"
}
never() { if capture | grep -E -- "$1" >/dev/null; then die "$2"; fi; }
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
mock_usage "$HOME/.claude=34=59" "$HOME/.claude-work=82=91"
"$FLEET" up >"$ROOT/up.log" 2>&1 &
UP_PID=$!

log "the pane in a scratch interface"
UI_DIR="$("$THURBOX_CLI" mod dir | sed -n 's/^dir: //p')"
case "$UI_DIR" in "$ROOT"/*) ;; *) die "interface '$UI_DIR' is outside the sandbox" ;; esac
"$THURBOX_CLI" mod new seed >/dev/null
rm -f "$UI_DIR"/mods/*_seed.lua
ln -sfn "$HERE" "$UI_DIR/thurbox-claude-accounts"
if [ -n "${THEME:-}" ]; then
  printf '{"theme":"%s"}\n' "$THEME" >"$(dirname "$UI_DIR")/interface.json"
fi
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

log "Alt+A opens the picker: one line per account with its plan, both quota bars and sessions"
send M-a
wait_for 'Claude accounts 3 accounts' "Alt+A did not open the pane with its summary"
wait_for '★ default +max +5h ▰+▱* +34% +wk ▰+▱* +59% +1 session' "no default row with plan, bars and sessions" 150
wait_for 'work +pro +5h ▰+▱* +82% +wk ▰+▱* +91%' "no work row"
wait_for 'team +○ logged out · enter: how to log in' "the logged-out team row does not say how to log in"
wait_for '\+ add account…' "no add row"
wait_for '▸ fix-login runs on default' "the header does not name the session's account"
never 'fix-login .*◆default' "the default account's row carries a chip"
never 'mock@example.invalid' "an email is on screen"
shot 03-accounts

log "the mouse: a click selects a row, the wheel moves the selection"
click 'team +○'
sleep 0.4
send p
wait_for '★ team' "a click on team did not select it" 100
wheel 'team +○' 65
sleep 0.4
send p
wait_for '★ work' "the wheel did not move the selection to work" 100

log "m picks a target, then asks to confirm the move"
send m
wait_for 'Move fix-login from default to…' "m did not open the target picker"
shot 04-pick
send Enter
wait_for 'Move fix-login from default to work\? It keeps its name' "enter on the target did not ask to confirm the move" 150
never 'Move fix-login from default to work\?.*…' "the confirmation is cut off"
wait_for 'work may not trust this folder' "the question does not mention the folder's trust"
shot 05-confirm
send y
wait_for 'moving fix-login to work' "the move did not start" 50
send x
send p
sleep 0.5
never 'Remove account' "a key acted while the move was running"
wait_for 'moved: fix-login now runs on work' "the move did not finish" 600
[ "$(task_field fix-login status.conversation)" = "$CONV" ] || die "fix-login did not resume $CONV"
[ "$(task_field fix-login spec.harness)" = claude-work ] || die "fix-login does not run on work"
wait_for '▸ fix-login runs on work' "the moved session is not selected" 150
wait_for 'fix-login .*◆work' "the moved session's row does not carry its new account" 150
shot 06-moved

log "by mouse alone: move here, then confirm"
wait_task fix-login status.agentState idle "fix-login never went idle on work"
click '→ move here'
wait_for 'Move fix-login from work to default\?' "a click on move here did not ask to confirm" 150
click 'esc cancel'
sleep 0.5
never 'Move fix-login from work to default\?' "a click on cancel did not cancel"
click '→ move here'
wait_for 'Move fix-login from work to default\?' "a second click on move here did not ask to confirm" 150
click 'enter confirm'
wait_for 'moved: fix-login now runs on default' "the move by mouse did not finish" 600
[ "$(task_field fix-login status.conversation)" = "$CONV" ] || die "fix-login left $CONV on the way back"

log "an interrupted move is shown, and one click finishes it"
MOVES="$XDG_STATE_HOME/thurbox-claude-accounts/moves"
"$FLEET" get task fix-login | python3 -c '
import json, sys
task = json.load(sys.stdin)
json.dump({"name": "fix-login", "task": task, "uid": task["metadata"]["uid"], "source": "default", "target": "work",
           "conversation": sys.argv[1], "directory": sys.argv[2], "children": [], "covered": [], "subscriptions": [],
           "notes": [], "sent": [], "phase": "deleting"}, open(sys.argv[3], "w"))' "$CONV" "$WS" "$MOVES/fix-login.json"
"$FLEET" delete task fix-login >/dev/null
send r
wait_for 'the move of fix-login to work stopped' "the interrupted move is not shown" 150
click 'the move of fix-login to work stopped'
wait_for 'moved: fix-login now runs on work' "a click did not finish the interrupted move" 600
[ "$(task_field fix-login status.conversation)" = "$CONV" ] || die "the finished move left $CONV"
wait_gone 'stopped: click' "the finished move is still shown"

log "a adds an account, and the add row says how to log in"
send a
wait_for 'name ▏ +then enter on it shows how to log in' "a did not open the name field"
send -l "review"
wait_for 'name review▏' "the name field does not echo what is typed"
shot 07-add
send Enter
wait_for 'added review: enter on it shows how to log in' "adding did not say how to go on" 100
wait_for 'review +○ logged out' "no review row" 150

log "a double-click starts a session on that account"
click 'work +pro' 2
wait_for 'work +pro .*2 sessions' "a double-click on work did not start a session on it" 300

log "enter on a logged-out account shows how to log in, and starts no session Fleet would hold"
click 'team +○'
sleep 0.4
send Enter
wait_for 'team is logged out: log in from a terminal, then press r' "enter on team did not say how to log in" 100
wait_for "CLAUDE_CONFIG_DIR=$HOME/.claude-team claude auth login" "the login command is not shown" 50
sleep 1
"$FLEET" list tasks --json | grep >/dev/null '"claude-team"' && die "enter on a logged-out account started a session"
shot 04-login

log "esc closes the pane, and the moved session keeps its row"
send Escape
sleep 0.5
never 'Claude accounts' "esc did not close the pane"
wait_for 'fix-log.*◆work' "the moved session has no row of its own" 150
never 'fix-log.*◆default' "the default account's row carries a chip"

log "the palette opens it"
send C-p
sleep 0.5
send -l "Claude accounts: open"
sleep 0.5
send Enter
wait_for 'Claude accounts' "the palette did not open the pane"

log "PASS"
