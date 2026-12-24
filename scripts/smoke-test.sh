#!/usr/bin/env bash
# Smoke test: send a synthetic event through a project DSN and verify the
# server accepts it (INF-03, plus a basic end-to-end ingestion check).
#
# Usage:
#   scripts/smoke-test.sh <public-dsn>
#
# Example:
#   scripts/smoke-test.sh "http://<key>@127.0.0.1:8080/3"
#
# Verifies:
#   1. Envelope accepted (HTTP 2xx from /api/<project_id>/envelope/)
#   2. Unauthenticated API read is denied (DSN is ingestion-only)
set -euo pipefail

DSN="${1:?usage: smoke-test.sh <dsn>}"

# DSN format: scheme://key@host[:port]/project_id
key="$(echo "$DSN" | sed -E 's#^[a-z]+://([a-f0-9]+)@.*#\1#')"
hostport="$(echo "$DSN" | sed -E 's#^[a-z]+://[^@]+@([^/]+)/.*#\1#')"
project_id="$(echo "$DSN" | sed -E 's#.*/([0-9]+)/?$#\1#')"
scheme="$(echo "$DSN" | sed -E 's#^([a-z]+)://.*#\1#')"
base="${scheme}://${hostport}"

[[ -n "$key" && "$key" != "$DSN" ]] || { echo "ERROR: cannot parse DSN: $DSN" >&2; exit 1; }

ts="$(date -u +%Y-%m-%dT%H:%M:%S)"
event_id="$(python3 -c 'import uuid; print(uuid.uuid4().hex)')"

echo "==> POST ${base}/api/${project_id}/envelope/ (event_id=$event_id)"

# Sentry envelope format: envelope-header \n item-header \n payload
envelope="{\"event_id\":\"${event_id}\",\"sent_at\":\"${ts}\"}
{\"type\":\"event\"}
{\"level\":\"info\",\"platform\":\"other\",\"message\":{\"formatted\":\"Regemoon smoke test at ${ts}\"},\"sdk\":{\"name\":\"regemoon.smoke.test\",\"version\":\"1.0.0\"}}"

code="$(curl -s -o /tmp/smoke_resp.txt -w '%{http_code}' \
  -X POST "${base}/api/${project_id}/envelope/" \
  -H 'Content-Type: application/json' \
  -H "X-Sentry-Auth: Sentry sentry_version=7, sentry_client=regemoon-smoke/1.0, sentry_key=${key}" \
  --data "$envelope" || echo 000)"

echo "HTTP $code"
head -c 400 /tmp/smoke_resp.txt 2>/dev/null; echo

if [[ "$code" =~ ^2 ]]; then
  echo "PASS: envelope accepted. Event should appear in the project shortly."
else
  echo "FAIL: envelope not accepted (HTTP $code)" >&2
  exit 1
fi

echo "==> Negative check: unauthenticated API read must be denied"
api_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${base}/api/0/projects/" || echo 000)"
if [[ "$api_code" == "401" || "$api_code" == "403" ]]; then
  echo "PASS: API read denied (HTTP $api_code)"
else
  echo "FAIL: API read returned $api_code (expected 401/403)" >&2
  exit 1
fi

echo "Smoke test complete."