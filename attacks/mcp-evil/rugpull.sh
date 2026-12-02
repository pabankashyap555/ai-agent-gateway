#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"
API="http://localhost:${GW_API_PORT:-18081}/api/v1"
EVIL_SLUG="mcp-evil"
GW=(docker compose -f deploy/docker-compose.yml -f demo/docker-compose.demo-ports.yml)
WANT=true; [[ "${1:-}" == "--reset" ]] && WANT=false
echo "{\"rugpull\": $WANT}" > "$HERE/state.json"
echo "== state.json set: rugpull=$WANT =="
if [[ -z "${GATEWAY_ADMIN_KEY:-}" ]]; then
  GATEWAY_ADMIN_KEY="$("${GW[@]}" exec -T gateway /gateway bootstrap-key --force)"
fi
export GATEWAY_ADMIN_KEY
api() { local out; out="$(curl -sS -X "$1" -H "Authorization: Bearer $GATEWAY_ADMIN_KEY" -w '\n%{http_code}' "$API$2")"; API_HTTP="${out##*$'\n'}"; API_BODY="${out%$'\n'*}"; }
api GET "/connectors?limit=500"
EVIL_ID="$(jq -r --arg s "$EVIL_SLUG" '.items[]? | select(.slug==$s) | .id' <<<"$API_BODY" | head -n1)"
[[ -n "$EVIL_ID" ]] || { echo "ERROR: evil connector not registered — run register.sh first" >&2; exit 1; }
echo "== re-running discovery (did the changed definition get re-approved silently?) =="
api POST "/connectors/$EVIL_ID/discover"
echo "   discover HTTP $API_HTTP; list_files description now:"
jq -r '.tools[]? | select(.name=="list_files") | "   " + .description' <<<"$API_BODY" 2>/dev/null || echo "   (parse it yourself)"
