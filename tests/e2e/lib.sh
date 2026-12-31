#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() {
  printf '\033[1;31mFAIL:\033[0m %s\n' "$*" >&2
  if [ -s "${ROOT:-}/up.log" ]; then
    printf '%s\n' '--- fleet up ---' >&2
    tail -n 40 "$ROOT/up.log" >&2 || true
  fi
  if [ -n "${FLEET:-}" ] && [ -n "${ROOT:-}" ]; then
    printf '%s\n' '--- tasks ---' >&2
    "$FLEET" list tasks --json 2>/dev/null | python3 -c '
import json, sys
try:
    tasks = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
for t in tasks:
    s = t.get("status") or {}
    print(t["metadata"]["name"], s.get("sessionState"), s.get("agentState"))
    for c in s.get("conditions") or []:
        print("  ", c.get("type"), c.get("status"), c.get("reason"), c.get("message") or "")
' >&2 || true
  fi
  if [ -n "${SCREEN:-}" ]; then
    printf '%s\n' '--- last frame ---' >&2
    capture >&2 || true
  fi
  exit 1
}

bin() {
  local dir="$1" name="$2"
  if [ -n "$dir" ]; then echo "$dir/$name"; else command -v "$name"; fi
}

THURBOX="$(bin "${THURBOX_BIN:-}" thurbox)" || die "thurbox not found"
THURBOX_CLI="$(bin "${THURBOX_BIN:-}" thurbox-cli)" || die "thurbox-cli not found"
FLEET="$(bin "${FLEET_BIN:-}" fleet)" || die "fleet not found"
RUNTIME_MUX="$(bin "${FLEET_BIN:-}" runtime-mux)" || die "runtime-mux not found"
WORKSPACE_GIT="$(bin "${FLEET_BIN:-}" workspace-git)" || die "workspace-git not found"
for tool in tmux python3; do command -v "$tool" >/dev/null || die "$tool not found"; done

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/claude-accounts-e2e.XXXXXX")"
export HOME="$ROOT/home" XDG_CONFIG_HOME="$ROOT/home/.config" XDG_DATA_HOME="$ROOT/home/.local/share"
export XDG_STATE_HOME="$ROOT/home/.local/state" XDG_CACHE_HOME="$ROOT/home/.cache"
export TMUX_TMPDIR="$ROOT/tmux" THURBOX_SOCKET="claude-accounts-e2e"
unset THURBOX_CONFIG_DIR THURBOX_DATA_DIR THURBOX_UI_DIR FLEET_CONFIG TMUX CLAUDE_CONFIG_DIR
unset FLEET_SIGNAL_FILE FLEET_EVENT_FILE FLEET_HARNESS FLEET_HARNESS_DIR FLEET_ASSET_DIR
mkdir -p "$HOME/.claude" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$TMUX_TMPDIR"
FAKES="$ROOT/fakes"
mkdir -p "$FAKES"
cp "$HERE"/tests/fakes/claude "$FAKES"/
ln -s "$FLEET" "$FAKES/fleet"
ln -s "$RUNTIME_MUX" "$FAKES/runtime-mux"
ln -s "$WORKSPACE_GIT" "$FAKES/workspace-git"
export PATH="$FAKES:$PATH"
USAGE="$ROOT/usage.json"
coproc USAGE_SERVER { exec "$HERE/tests/fakes/usage-server" "$USAGE"; }
USAGE_PID=$USAGE_SERVER_PID
read -r USAGE_PORT <&"${USAGE_SERVER[0]}"
export CLAUDE_ACCOUNTS_USAGE_URL="http://127.0.0.1:$USAGE_PORT/usage"
SCREEN=""

stop_all() {
  [ -n "${USAGE_PID:-}" ] && kill "$USAGE_PID" >/dev/null 2>&1 || true
  [ -n "${UP_PID:-}" ] && kill "$UP_PID" >/dev/null 2>&1 && timeout 10 tail --pid="$UP_PID" -f /dev/null || true
  [ -n "$SCREEN" ] && tmux -L "$SCREEN" kill-server >/dev/null 2>&1 || true
  tmux -L "$THURBOX_SOCKET" kill-server >/dev/null 2>&1 || true
  for sock in "$TMUX_TMPDIR"/tmux-*/*; do
    [ -S "$sock" ] && tmux -S "$sock" kill-server >/dev/null 2>&1 || true
  done
  if [ -n "${KEEP:-}" ]; then echo "sandbox kept at $ROOT"; else rm -rf "$ROOT"; fi
}
trap stop_all EXIT INT TERM

mock_login() {
  local dir="$1" plan="$2" organization="${3:-org-1}"
  mkdir -p "$dir"
  printf '{"loggedIn":true,"email":"mock@example.invalid","subscriptionType":"%s","loginExpiresAt":"2027-03-01T00:00:00Z","organization":"%s"}\n' "$plan" "$organization" >"$dir/fake-auth.json"
  printf '{"claudeAiOauth":{"accessToken":"mock-%s","expiresAt":4102444800000}}\n' "$(basename "$dir")" >"$dir/.credentials.json"
}

mock_usage() {
  python3 - "$USAGE" "$@" <<'PY'
import json, os, sys, datetime
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
at = lambda **d: (now + datetime.timedelta(**d)).isoformat()
out, *pairs = sys.argv[1:]
answers = {}
for pair in pairs:
    path, five, week = pair.split("=")
    answers["mock-" + os.path.basename(path)] = {
        "five_hour": {"utilization": 100 - int(five), "resets_at": at(hours=2, minutes=31)},
        "seven_day": {"utilization": 100 - int(week), "resets_at": at(days=3, hours=4)},
    }
json.dump(answers, open(out, "w"))
PY
}

fleet_init() {
  "$FLEET" init >/dev/null
  export FLEET_CONFIG="$XDG_CONFIG_HOME/fleet/config.toml"
}

task_field() {
  "$FLEET" get task "$1" 2>/dev/null | python3 -c "import json,sys; v=json.load(sys.stdin); [v:=(v or {}).get(k) for k in sys.argv[1].split('.')]; print(v if v is not None else '')" "$2"
}

wait_task() {
  local task="$1" field="$2" want="$3" what="$4" tries="${5:-150}"
  for _ in $(seq "$tries"); do
    [ "$(task_field "$task" "$field")" = "$want" ] && return 0
    sleep 0.2
  done
  die "$what (Task $task $field is '$(task_field "$task" "$field")', want '$want')"
}

wait_conversation() {
  local task="$1" tries="${2:-150}" got
  for _ in $(seq "$tries"); do
    got="$(task_field "$task" status.conversation)"
    [ -n "$got" ] && { echo "$got"; return 0; }
    sleep 0.2
  done
  die "Task $task never reported a conversation"
}
