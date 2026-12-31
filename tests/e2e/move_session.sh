#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

log "a Fleet of its own, with the mux runtime, under a throwaway HOME"
fleet_init
mock_login "$HOME/.claude" max
"$HERE/bin/claude-accounts" add work >/dev/null
mock_login "$HOME/.claude-work" pro
"$FLEET" version --json | grep >/dev/null '"claude-work"' || die "Fleet does not list the claude-work harness"

"$FLEET" up >"$ROOT/up.log" 2>&1 &
UP_PID=$!

REPO="$ROOT/repo"
git init -q -b main "$REPO"
git -C "$REPO" -c user.name=demo -c user.email=demo@example.invalid commit -q --allow-empty -m init
log "an interactive session on the default account, in a worktree that Fleet made"
"$FLEET" apply --create-only -f - >/dev/null <<JSON
{"apiVersion":"fleet/v1alpha1","kind":"Task","metadata":{"name":"orig","labels":{"thurbox.dev/name":"Fix login"}},
 "spec":{"harness":"claude","host":"local","workspace":["git+file://$REPO?branch=fix#main"],"dispatch":true}}
JSON
CONV="$(wait_conversation orig)"
wait_task orig status.agentState idle "orig never went idle"
WS="$("$FLEET" get task orig | python3 -c 'import json,sys; print(json.load(sys.stdin)["status"]["workspace"]["dirs"][0])')"
SLUG="$HOME/.claude/projects/$(printf '%s' "$WS" | sed 's/[^A-Za-z0-9]/-/g')"
[ -f "$SLUG/$CONV.jsonl" ] || die "no transcript for $CONV in the default account"

log "move it to the work account"
"$HERE/bin/claude-accounts" move orig work | tee "$ROOT/move.out" | grep >/dev/null $'^ok\tmoved\torig\torig-work\twork' ||
  die "move did not succeed: $(cat "$ROOT/move.out")"

log "the moved session resumed the same conversation, in the work account's directory"
[ "$(task_field orig-work status.conversation)" = "$CONV" ] || die "orig-work did not resume $CONV"
[ "$(task_field orig-work spec.harness)" = "claude-work" ] || die "orig-work does not run claude-work"

WORK_SLUG="$HOME/.claude-work/projects/$(basename "$SLUG")"
grep -q '"resumed": true' "$WORK_SLUG/$CONV.jsonl" || die "the work account's copy was not resumed"
python3 - "$FLEET_CONFIG" "$CONV" "$HOME/.claude-work" <<'PY' || die "the fake agent saw no resume in the work account"
import json, os, sys, glob, tomllib
config, conv, work = sys.argv[1:]
data = tomllib.load(open(config, "rb"))["data"]["dir"]
lines = [json.loads(l) for f in glob.glob(os.path.join(data, "signals", "fake-claude.log")) for l in open(f)]
assert any(l["config"] == work and l["conversation"] == conv and l["resumed"] for l in lines), lines
PY

log "the original is kept: paused, labelled, its transcript and directory untouched"
[ -f "$SLUG/$CONV.jsonl" ] || die "the original transcript is gone"
[ -d "$WS" ] || die "the workspace directory is gone"
"$FLEET" get task orig | grep >/dev/null '"claude-accounts.thurbox.dev/moved-to": *"orig-work"' || die "orig is not labelled moved-to"
"$FLEET" get task orig | grep >/dev/null '"thurbox.dev/name": *"Fix login (moved)"' || die "orig was not renamed"
wait_task orig status.sessionState Paused "orig was not paused"

log "a second move of the original is refused"
if "$HERE/bin/claude-accounts" move orig work >"$ROOT/again.out"; then die "a second move was accepted"; fi
grep -q 'already moved' "$ROOT/again.out" || die "the refusal does not say why: $(cat "$ROOT/again.out")"

log "PASS"
