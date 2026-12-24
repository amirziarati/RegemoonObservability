#!/usr/bin/env bash
# Bootstrap the first administrator account for a fresh GlitchTip instance.
#
# Usage:
#   scripts/bootstrap-admin.sh <email>
#
# Reads the password interactively (twice); never stored in files or history.
# Registration is disabled by default (ENABLE_USER_REGISTRATION=False), so the
# first account must be created this way. After the first user exists, further
# users are created from the admin UI or by invitation.
set -euo pipefail
cd "$(dirname "$0")/.."

EMAIL="${1:?usage: bootstrap-admin.sh <email>}"

read -r -s -p "Admin password: " PASS1; echo
read -r -s -p "Repeat password: " PASS2; echo
[[ "$PASS1" == "$PASS2" && -n "$PASS1" ]] || { echo "ERROR: passwords empty or mismatched" >&2; exit 1; }

GT_CONTAINER="$(docker compose ps -q glitchtip)"
[[ -n "$GT_CONTAINER" ]] || { echo "ERROR: stack not running" >&2; exit 1; }

# Check no users exist yet (first-user-wins policy).
existing="$(docker compose exec -T glitchtip python manage.py shell -c "from django.contrib.auth import get_user_model; print(get_user_model().objects.count())" | tail -1)"
if [[ "$existing" != "0" ]]; then
  echo "ERROR: users already exist ($existing). Create additional users from the admin UI instead." >&2
  exit 1
fi

echo "==> Creating superuser ${EMAIL}"
docker compose exec -T glitchtip env \
  DJANGO_SUPERUSER_PASSWORD="$PASS1" \
  python manage.py createsuperuser --noinput --email "$EMAIL"

echo "Done. Log in at ${GLITCHTIP_DOMAIN:-http://127.0.0.1:8080}/ and create the Regemoon organization."