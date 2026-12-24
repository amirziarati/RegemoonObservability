#!/usr/bin/env bash
# Deploy (or update) the GlitchTip stack.
#
# Usage:
#   scripts/deploy.sh              # pull images (if updated), start stack
#   scripts/deploy.sh --no-pull    # start without pulling
#
# Prereq: .env exists (run scripts/generate-secrets.sh first).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f .env ]]; then
  echo "ERROR: .env missing. Run scripts/generate-secrets.sh, edit it, then retry." >&2
  exit 1
fi

# Validate required secrets are set.
missing=0
for var in SECRET_KEY POSTGRES_PASSWORD VALKEY_PASSWORD GLITCHTIP_DOMAIN; do
  val="$(grep -E "^${var}=.+$" .env || true)"
  if [[ -z "$val" ]]; then
    echo "ERROR: ${var} is not set in .env" >&2
    missing=1
  fi
done
[[ $missing -eq 0 ]] || exit 1

if [[ "${1:-}" != "--no-pull" ]]; then
  echo "==> Pulling pinned images"
  docker compose pull
fi

echo "==> Starting stack"
docker compose up -d

echo "==> Waiting for health"
for i in $(seq 1 60); do
  status="$(docker inspect --format '{{.State.Health.Status}}' "$(docker compose ps -q glitchtip)" 2>/dev/null || echo starting)"
  if [[ "$status" == "healthy" ]]; then
    echo "glitchtip is healthy after ${i}0s"
    exit 0
  fi
  sleep 10
done

echo "ERROR: glitchtip did not become healthy in 10 minutes. Logs:" >&2
docker compose logs --tail 100 glitchtip >&2
exit 1