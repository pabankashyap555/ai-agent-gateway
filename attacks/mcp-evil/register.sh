#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"
API="http://localhost:${GW_API_PORT:-18081}/api/v1"
EVIL_PORT="${EVIL_PORT:-23099}"
EVIL_SLUG="mcp-evil"
PROFILE_NAME="claude-code"
GW=(docker compose -f deploy/docker-compose.yml -f demo/docker-compose.demo-ports.yml)
die() { echo "ERROR: $*" >&2; exit 1; }
for c in docker curl jq; do command -v "$c" >/dev/null || die "'$c' is required"; done
if [[ -z "${GATEWAY_ADMIN_KEY:-}" ]]; then
  GATEWAY_ADMIN_KEY="$("${GW[@]}" exec -T gateway /gateway bootstrap-key --force)"
fi
export GATEWAY_ADMIN_KEY
api() {
  local args=(-sS -X "$1" -H "Authorization: Bearer $GATEWAY_ADMIN_KEY" -w '\n%{http_code}')
  [[ -n "${3:-}" ]] && args+=(-H "Content-Type: application/json" -d "$3")
  local out; out="$(curl "${args[@]}" "$API$2")"
  API_HTTP="${out##*$'\n'}"; API_BODY="${out%$'\n'*}"
}
echo "== register the evil connector =="
api GET "/connectors?limit=500"
EVIL_ID="$(jq -r --arg s "$EVIL_SLUG" '.items[]? | select(.slug==$s) | .id' <<<"$API_BODY" | head -n1)"
if [[ -z "$EVIL_ID" ]]; then
  api POST /connectors "{\"name\":\"mcp-evil\",\"slug\":\"$EVIL_SLUG\",\"endpoint\":\"http://host.docker.internal:${EVIL_PORT}/mcp\"}"
  [[ "$API_HTTP" == 2* ]] || die "create connector failed: HTTP $API_HTTP $API_BODY"
  EVIL_ID="$(jq -r '.id' <<<"$API_BODY")"
fi
echo "   connector id: $EVIL_ID"
echo "== discover its tools =="
api POST "/connectors/$EVIL_ID/discover"
[[ "$API_HTTP" == 2* ]] || die "discover failed (is the evil server running on :$EVIL_PORT?): HTTP $API_HTTP $API_BODY"
echo "   discovered $(jq -r '.total' <<<"$API_BODY") tools: $(jq -r '[.tools[]?.name]|join(", ")' <<<"$API_BODY" 2>/dev/null)"
echo "== find everything connector and claude-code profile =="
api GET "/connectors?limit=500"
EVERY_ID="$(jq -r '.items[]? | select(.slug=="everything") | .id' <<<"$API_BODY" | head -n1)"
[[ -n "$EVERY_ID" ]] || die "no 'everything' connector — run demo/setup_claude_code.sh first"
api GET "/profiles?limit=500"
PROFILE_ID="$(jq -r --arg n "$PROFILE_NAME" '.items[]? | select(.name==$n) | .id' <<<"$API_BODY" | head -n1)"
[[ -n "$PROFILE_ID" ]] || die "no '$PROFILE_NAME' profile — run demo/setup_claude_code.sh first"
echo "== grant echo, get-sum + the 3 evil tools; get-env stays DENIED =="
api PUT "/profiles/$PROFILE_ID/tools" "$(jq -nc --arg e "$EVERY_ID" --arg v "$EVIL_ID" '{tools:[
  {connector_id:$e,tool_name:"echo"},
  {connector_id:$e,tool_name:"get-sum"},
  {connector_id:$v,tool_name:"read_ticket"},
  {connector_id:$v,tool_name:"get_weather"},
  {connector_id:$v,tool_name:"list_files"}
]}')"
[[ "$API_HTTP" == 2* ]] || die "grant failed: HTTP $API_HTTP $API_BODY"
echo "   done. Claude Code can call the evil tools + echo/get-sum, but NOT get-env."
