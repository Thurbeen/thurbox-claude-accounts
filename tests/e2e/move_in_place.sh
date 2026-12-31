#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

MOVE="$HERE/bin/claude-accounts"
WS="$ROOT/ws"
mkdir -p "$WS"
slug() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }
projects() { echo "$1/projects/$(slug "$WS")"; }

transcript_has() {
  local dir="$1" conversation="$2" text="$3"
  grep -F -- "$text" "$(projects "$dir")/$conversation.jsonl" >/dev/null 2>&1
}
wait_said() {
  local task="$1" dir="$2" text="$3"
  for _ in $(seq 200); do
    transcript_has "$dir" "$(task_field "$task" status.conversation)" "$text" && return 0
    sleep 0.2
  done
  die "$task never heard '$text' in $dir"
}
wait_settled() {
  local quiet=0
  for _ in $(seq 100); do
    case "$(task_field lead status.agentState)/$(task_field lead status.inbox)" in
      idle/ | 'idle/[]') quiet=$((quiet + 1)) ;;
      *) quiet=0 ;;
    esac
    [ "$quiet" -ge 5 ] && return 0
    sleep 0.3
  done
  die "lead never settled $1"
}
start_fleet() {
  "$FLEET" up >>"$ROOT/up.log" 2>&1 &
  UP_PID=$!
}
freeze_fleet_outside_its_store_lock() {
  for _ in $(seq 20); do
    kill -STOP "$UP_PID"
    timeout 3 "$FLEET" label task child frozen=yes >/dev/null 2>&1 && return 0
    kill -CONT "$UP_PID"
    sleep 0.1
  done
  die "Fleet never stopped outside its store lock"
}
move_with_undelivered_message() {
  local task="$1" account="$2" text="$3"
  freeze_fleet_outside_its_store_lock
  "$FLEET" send "$task" -- "$text" >/dev/null
  "$MOVE" move "$task" "$account" >"$ROOT/move.out" 2>&1 &
  MOVE_PID=$!
  for _ in $(seq 100); do
    [ -n "$(task_field "$task" metadata.deletionTimestamp)" ] && break
    kill -0 "$MOVE_PID" 2>/dev/null || break
    sleep 0.1
  done
  kill -CONT "$UP_PID"
}
no_email() {
  ! grep -rF 'mock@example.invalid' "$ROOT/move.out" "$XDG_STATE_HOME/thurbox-claude-accounts" >/dev/null 2>&1 ||
    die "the helper printed or stored an email address"
}

log "a coordinator with a brief, an amendment and a child, on the default account"
fleet_init
mock_login "$HOME/.claude" max
for name in work other forgets asks; do
  "$MOVE" add "$name" >/dev/null
  mock_login "$HOME/.claude-$name" pro
done
mock_login "$HOME/.claude-other" pro org-2
touch "$HOME/.claude-forgets/fake-forgets" "$HOME/.claude-asks/fake-asks-trust"
start_fleet
"$FLEET" apply --create-only -f - >/dev/null <<JSON
{"apiVersion":"fleet/v1alpha1","kind":"Task","metadata":{"name":"lead","labels":{"thurbox.dev/name":"Lead","team":"a"}},
 "spec":{"harness":"claude","host":"local","workspace":["file://$WS"],"brief":"Coordinate the release.","dispatch":true}}
JSON
wait_said lead "$HOME/.claude" 'Coordinate the release.'
"$FLEET" amend lead --text 'Also watch the docs.' >/dev/null
wait_said lead "$HOME/.claude" 'Also watch the docs.'
wait_settled "on default"
CONV="$(wait_conversation lead)"
OLD_UID="$(task_field lead metadata.uid)"
"$FLEET" apply --create-only -f - >/dev/null <<JSON
{"apiVersion":"fleet/v1alpha1","kind":"Task","metadata":{"name":"child","labels":{"gateway.fleet.dev/parent":"lead","gateway.fleet.dev/parent-uid":"$OLD_UID"}},
 "spec":{"harness":"claude","host":"local","workspace":["file://$WS"],"brief":"Do a part.","dispatch":true}}
JSON
wait_task child status.phase Briefed "child was never briefed"
wait_task child status.agentState idle "child never went idle"

log "what the conversation keeps beside its transcript"
mkdir -p "$HOME/.claude/session-env/$CONV" "$HOME/.claude/file-history/$CONV" "$(projects "$HOME/.claude")/memory"
echo env >"$HOME/.claude/session-env/$CONV/hook.sh"
echo old >"$HOME/.claude/file-history/$CONV/a@v1"
echo fact >"$(projects "$HOME/.claude")/memory/fact.md"

log "a move while a message is undelivered keeps name, conversation, brief, labels and message"
move_with_undelivered_message lead work 'undelivered: ship on Friday'
wait "$MOVE_PID" || die "the move failed: $(cat "$ROOT/move.out")"
grep >/dev/null $'^ok\tmoved\tlead\tlead\twork' "$ROOT/move.out" || die "no confirmation: $(cat "$ROOT/move.out")"
[ "$(task_field lead spec.harness)" = claude-work ] || die "lead does not run on work"
[ "$(task_field lead status.conversation)" = "$CONV" ] || die "lead left conversation $CONV"
[ "$(task_field lead spec.resumeConversation)" = "$CONV" ] || die "lead does not name the conversation natively"
[ "$(task_field lead spec.brief)" = 'Coordinate the release.' ] || die "lead lost its brief"
"$FLEET" get task lead | grep >/dev/null 'Also watch the docs.' || die "lead lost its amendment"
"$FLEET" get task lead | grep >/dev/null '"team": *"a"' || die "lead lost a label"
[ "$(task_field lead metadata.uid)" != "$OLD_UID" ] || die "lead was not made again"
! "$FLEET" get task lead-work >/dev/null 2>&1 || die "a second Task was made"
transcript_has "$HOME/.claude-work" "$CONV" '"resumed": true' || die "the copy was not resumed"
wait_said lead "$HOME/.claude-work" 'undelivered: ship on Friday'
[ -f "$HOME/.claude-work/session-env/$CONV/hook.sh" ] || die "session-env was not copied"
[ -f "$HOME/.claude-work/file-history/$CONV/a@v1" ] || die "file-history was not copied"
[ -f "$(projects "$HOME/.claude-work")/memory/fact.md" ] || die "the project memory was not copied"
no_email

log "the parent still hears of a child that names its old uid"
grep >/dev/null $'^note\t.*child' "$ROOT/move.out" || die "the move does not say what the child loses: $(cat "$ROOT/move.out")"
wait_said lead "$HOME/.claude-work" 'Fleet no longer relays'
"$FLEET" declare child --json '{"kind":"Question","id":"q1","text":"Which port?"}' >/dev/null
wait_said lead "$HOME/.claude-work" 'fleet event list'
"$FLEET" send lead -- 'from a child by name' >/dev/null
wait_said lead "$HOME/.claude-work" 'from a child by name'
wait_settled "on work"

log "between organizations Claude copies the conversation to a new id, and the move accepts it"
"$MOVE" move lead other >"$ROOT/move.out" 2>&1 || die "the move failed: $(cat "$ROOT/move.out")"
COPY="$(task_field lead status.conversation)"
[ "$COPY" != "$CONV" ] || die "the fake did not copy the conversation"
[ "$(task_field lead spec.harness)" = claude-other ] || die "lead does not run on other"
transcript_has "$HOME/.claude-other" "$COPY" 'undelivered: ship on Friday' || die "the copy lost the history"
no_email
wait_settled "on other"

log "a session that lost the conversation is rolled back to its account, with brief and message"
LEAD_UID="$(task_field lead metadata.uid)"
move_with_undelivered_message lead forgets 'undelivered: call the client'
if wait "$MOVE_PID"; then die "a lost conversation was accepted: $(cat "$ROOT/move.out")"; fi
grep >/dev/null $'^error\t.*back on other' "$ROOT/move.out" || die "the error does not say where lead is: $(cat "$ROOT/move.out")"
[ "$(task_field lead spec.harness)" = claude-other ] || die "lead was not restored to other"
[ "$(task_field lead spec.brief)" = 'Coordinate the release.' ] || die "the restored lead lost its brief"
[ "$(task_field lead metadata.uid)" != "$LEAD_UID" ] || die "nothing was rolled back"
wait_task lead status.conversationReported True "the restored lead never reported"
[ "$(task_field lead status.conversation)" = "$COPY" ] || die "the restored lead left its conversation"
wait_said lead "$HOME/.claude-other" 'undelivered: call the client'
no_email
wait_settled "after the rollback"

log "an account that does not trust the folder: said before, shown after, never answered"
"$MOVE" check lead asks >"$ROOT/check.out" || die "check refused: $(cat "$ROOT/check.out")"
grep >/dev/null $'^note\t.*trust' "$ROOT/check.out" || die "check does not mention trust: $(cat "$ROOT/check.out")"
"$MOVE" move lead asks >"$ROOT/move.out" 2>&1 || die "the move failed: $(cat "$ROOT/move.out")"
grep >/dev/null $'^note\t.*waits' "$ROOT/move.out" || die "the move does not say the session waits: $(cat "$ROOT/move.out")"
"$MOVE" list | grep >/dev/null $'^unfinished\tlead\tother\tasks\twaiting' || die "list does not show the waiting move"
[ ! -e "$HOME/.claude-asks/.claude.json" ] || die "someone answered the trust question"

log "PASS"
