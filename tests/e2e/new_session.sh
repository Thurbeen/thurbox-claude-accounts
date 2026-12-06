#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

log "Fleet already runs when the account is added, as it does on a user's machine"
fleet_init
mock_login "$HOME/.claude" max
"$FLEET" up >"$ROOT/up.log" 2>&1 &
UP_PID=$!
wait_up() {
  for _ in $(seq 100); do
    grep -q "reconciling all Tasks" "$ROOT/up.log" && return 0
    sleep 0.2
  done
  die "fleet up did not start: $(cat "$ROOT/up.log")"
}
wait_up

log "add the work account"
"$HERE/bin/claude-accounts" add work | tee "$ROOT/add.out"
mock_login "$HOME/.claude-work" pro
grep -q $'^ok\tadded\twork' "$ROOT/add.out" || die "add failed: $(cat "$ROOT/add.out")"
if grep -q $'^ok\tadded\twork\trestart-needed' "$ROOT/add.out"; then
  log "the helper says fleet up must restart to load claude-work: restart it, as the user would"
  kill "$UP_PID"
  wait "$UP_PID" 2>/dev/null || true
  : >"$ROOT/up.log"
  "$FLEET" up >"$ROOT/up.log" 2>&1 &
  UP_PID=$!
  wait_up
fi

log "a session on the work account, as the pane creates it"
WS="$ROOT/repo"
mkdir -p "$WS"
git -C "$WS" init -q -b main
git -C "$WS" -c user.name=demo -c user.email=demo@example.invalid commit -q --allow-empty -m init
"$FLEET" apply --create-only -f - >/dev/null <<JSON
{"apiVersion":"fleet/v1alpha1","kind":"Task","metadata":{"name":"work-repo-1","labels":{"thurbox.dev/name":"work-repo-1"}},
 "spec":{"harness":"claude-work","host":"local","workspace":["git+file://$WS?branch=work-repo-1"],"dispatch":true}}
JSON

for _ in $(seq 300); do
  lost="$("$FLEET" get task work-repo-1 | python3 -c '
import json, sys
t = json.load(sys.stdin)
for c in t.get("status", {}).get("conditions", []):
    if c.get("type") == "SessionLost" and c.get("status") == "True":
        print(c.get("reason"), c.get("message"))
')"
  [ -z "$lost" ] || die "the work session is lost: $lost"
  [ "$(task_field work-repo-1 status.agentState)" = idle ] && break
  sleep 0.2
done
[ "$(task_field work-repo-1 status.agentState)" = idle ] || die "the work session never went idle"
case "$(task_field work-repo-1 status.sessionState)" in
  Running | Idle) ;;
  *) die "the work session is $(task_field work-repo-1 status.sessionState), not running" ;;
esac
grep -q "\"config\": \"$HOME/.claude-work\"" "$("$FLEET" version --json >/dev/null; python3 -c '
import sys, tomllib, os
print(os.path.join(tomllib.load(open(sys.argv[1], "rb"))["data"]["dir"], "signals", "fake-claude.log"))
' "$FLEET_CONFIG")" || die "the agent did not start in the work account's directory"

log "PASS"
