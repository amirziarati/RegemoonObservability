#!/usr/bin/env bash
# SEC-01/SEC-03/SEC-04 acceptance checks for the Regemoon GlitchTip stack.
# Run after deploy; exits non-zero on any failure.
#
# Usage: scripts/security-checks.sh [base-url]
set -uo pipefail

BASE="${1:-http://127.0.0.1:8080}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOKEN_FILE="${TOKEN_FILE:-$SCRIPT_DIR/../secrets/local-credentials.txt}"
FAIL=0

check() { # check <label> <expected-code> <actual-code>
    if [[ "$2" == "$3" ]]; then
        echo "PASS: $1 (HTTP $3)"
    else
        echo "FAIL: $1 (expected $2, got $3)"
        FAIL=1
    fi
}

echo "== SEC-01: unauthenticated access denied (except public ingestion) =="
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$BASE/api/0/projects/")
check "unauth API project list" 401 "$code"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$BASE/api/0/organizations/regemoon/")
check "unauth API org detail" 401 "$code"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST "$BASE/mcp" \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
check "unauth MCP tools/list" 401 "$code"
# Public ingestion with a DSN key must remain reachable (documented public
# ingestion). Parse the aigate-android DSN like smoke-test.sh does.
DSN_LINE=$(grep -m1 "DSN aigate-android" "$TOKEN_FILE")
DSN=$(echo "$DSN_LINE" | sed -E 's#^DSN aigate-android: ##')
KEY=$(echo "$DSN" | sed -E 's#^([a-z]+)://([^@]+)@.*#\2#')
PROJ_ID=$(echo "$DSN" | sed -E 's#.*/([0-9]+)/?$#\1#')
ts=$(date -u +%Y-%m-%dT%H:%M:%S)
event_id=$(python3 -c 'import uuid; print(uuid.uuid4().hex)')
envelope="{\"event_id\":\"${event_id}\",\"sent_at\":\"${ts}\"}
{\"type\":\"event\"}
{\"level\":\"info\",\"platform\":\"other\",\"message\":{\"formatted\":\"SEC-01/03 public ingestion probe at ${ts}\"},\"sdk\":{\"name\":\"regemoon.security.checks\",\"version\":\"1.0.0\"}}"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -X POST "$BASE/api/$PROJ_ID/envelope/" \
    -H 'Content-Type: application/json' \
    -H "X-Sentry-Auth: Sentry sentry_version=7, sentry_client=regemoon-security/1.0, sentry_key=${KEY}" \
    --data "$envelope" || echo 000)
if [[ "$code" =~ ^2 ]]; then
    echo "PASS: public DSN ingestion reachable (HTTP $code)"
else
    echo "FAIL: public DSN ingestion (expected 2xx, got $code)"
    FAIL=1
fi

echo "== SEC-03: ingest rate limiting / oversized payload =="
# Oversized body (>1MB envelope). Write to a temp file to avoid argv limits;
# the server/nginx must reject or accept gracefully, never 5xx.
tmpbig=$(mktemp)
head -c 2097152 /dev/zero | base64 > "$tmpbig"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 -X POST "$BASE/api/$PROJ_ID/envelope/" \
    -H 'Content-Type: application/json' \
    -H "X-Sentry-Auth: Sentry sentry_version=7, sentry_client=regemoon-security/1.0, sentry_key=${KEY}" \
    --data-binary "@$tmpbig" || echo 000)
rm -f "$tmpbig"
if [[ "$code" == "413" || "$code" == "400" || "$code" == "429" || "$code" =~ ^2 ]]; then
    echo "PASS: oversized payload handled gracefully (HTTP $code)"
else
    echo "FAIL: oversized payload (unexpected HTTP $code)"
    FAIL=1
fi

echo "== SEC-04: read-only MCP token cannot mutate =="
RO_TOKEN=$(grep -A1 "agent-readonly" "$TOKEN_FILE" | tail -1 | tr -d '[:space:]')
resp=$(curl -s --max-time 15 -X POST "$BASE/mcp" \
    -H "Authorization: Bearer $RO_TOKEN" -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"update_issue","arguments":{"organization_slug":"regemoon","project_slug":"acceptance-tests","issue_id":"1","status":"resolved"}}}')
if echo "$resp" | grep -q "lacks required scope\|isError\":true\|forbidden"; then
    echo "PASS: read-only token write rejected"
else
    echo "FAIL: read-only token write NOT rejected: ${resp:0:200}"
    FAIL=1
fi
# ... but read works
resp=$(curl -s --max-time 15 -X POST "$BASE/mcp" \
    -H "Authorization: Bearer $RO_TOKEN" -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_issues","arguments":{"organization_slug":"regemoon","project_slug":"acceptance-tests","limit":1}}}')
if echo "$resp" | grep -q '"result"'; then
    echo "PASS: read-only token read works"
else
    echo "FAIL: read-only token read broken"
    FAIL=1
fi

echo
if [[ "$FAIL" == "0" ]]; then echo "ALL SECURITY CHECKS PASSED"; else echo "SECURITY CHECKS FAILED"; exit 1; fi