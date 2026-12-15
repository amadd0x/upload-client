#!/usr/bin/env bash
# Run a command while holding the team's single server connection.
# The server allows one connection per token, so parallel worktrees/agents
# must take turns. Usage: tools/server-lock.sh godot --headless --path . -- --test=skills
set -uo pipefail
LOCK="${DUNGEON_LOCK_DIR:-/tmp/dungeon-jam-server.lock}"
waited=0
until mkdir "$LOCK" 2>/dev/null; do
  holder="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [[ -n "$holder" ]] && ! kill -0 "$holder" 2>/dev/null; then
    echo "[lock] clearing stale lock from pid $holder" >&2
    rm -rf "$LOCK"; continue
  fi
  (( waited % 15 == 0 )) && echo "[lock] waiting for server lock (held by ${holder:-?})..." >&2
  sleep 1; waited=$((waited + 1))
  (( waited > 900 )) && { echo "[lock] gave up after 15 min" >&2; exit 75; }
done
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT
"$@"
