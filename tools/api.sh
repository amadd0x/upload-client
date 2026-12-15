#!/usr/bin/env bash
# Query the jam server's HTTP debug API with our token.
# Usage: tools/api.sh <endpoint> [key=value ...]
#   tools/api.sh problems
#   tools/api.sh checks
#   tools/api.sh trace seq=1234
#   tools/api.sh log fromSeq=100 toSeq=200
set -euo pipefail
cd "$(dirname "$0")/.." >/dev/null

if [[ -z "${DUNGEON_TOKEN:-}" && -f .env ]]; then
  DUNGEON_TOKEN="$(grep -E '^DUNGEON_TOKEN=' .env | head -1 | cut -d= -f2- | tr -d '"')"
fi
: "${DUNGEON_TOKEN:?set DUNGEON_TOKEN or create .env (see .env.example)}"
if [[ -z "${DUNGEON_HTTP:-}" ]]; then
  url="${DUNGEON_URL:-}"
  if [[ -z "$url" && -f .env ]]; then
    url="$(grep -E '^DUNGEON_URL=' .env | head -1 | cut -d= -f2- | tr -d '"')"
  fi
  : "${url:?set DUNGEON_HTTP or DUNGEON_URL (see .env.example)}"
  url="${url/#wss:/https:}"; url="${url/#ws:/http:}"
  DUNGEON_HTTP="${url%/}"
fi
BASE="$DUNGEON_HTTP"

endpoint="${1:?endpoint, e.g. problems | checks | health | trace | log}"
shift
query=""
for kv in "$@"; do query+="${query:+&}$kv"; done

curl -fsS -H "Authorization: Bearer ${DUNGEON_TOKEN}" "${BASE}/api/${endpoint}${query:+?$query}"
echo
