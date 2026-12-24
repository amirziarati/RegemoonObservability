#!/usr/bin/env bash
# Health check for the crash reporting stack. Suitable for cron/systemd timer.
# Exit 0 = healthy, non-zero = problem (print details to stderr).
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0

for svc in postgres valkey glitchtip; do
  cid="$(docker compose ps -q "$svc" 2>/dev/null || true)"
  if [[ -z "$cid" ]]; then
    echo "FAIL: service $svc has no container" >&2; fail=1; continue
  fi
  state="$(docker inspect --format '{{.State.Status}}' "$cid")"
  health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid")"
  if [[ "$state" != "running" ]]; then
    echo "FAIL: $svc state=$state" >&2; fail=1
  elif [[ "$health" == "unhealthy" ]]; then
    echo "FAIL: $svc health=$health" >&2; fail=1
  else
    echo "OK: $svc state=$state health=$health"
  fi
done

# HTTP check through the published port (bypasses nginx; nginx checked separately).
if [[ -f .env ]]; then set -a; source .env; set +a; fi
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://127.0.0.1:${GLITCHTIP_BIND_PORT:-8000}/_health/ || echo 000)"
if [[ "$code" =~ ^[23] ]]; then
  echo "OK: glitchtip HTTP $code"
else
  echo "FAIL: glitchtip HTTP returned $code" >&2; fail=1
fi

# Disk usage guard: warn above 85% on the docker root.
use="$(df --output=pcent /var/lib/docker 2>/dev/null | tail -1 | tr -dc '0-9' || echo 0)"
if [[ "${use:-0}" -gt 85 ]]; then
  echo "WARN: docker disk usage at ${use}%" >&2; fail=1
fi

exit $fail