#!/usr/bin/env bash
# Restore GlitchTip from a backup created by scripts/backup.sh.
#
# Usage:
#   scripts/restore.sh backups/glitchtip-db-<TS>.sql.gz backups/filestore-<TS>.tar.gz
#
# WARNING: destructive — drops the current database and replaces filestore
# contents. The stack is stopped first and only restarted after restore.
# For verification, prefer restoring into an ISOLATED copy (see docs):
#   scripts/restore.sh --isolated <db> <filestore>
set -euo pipefail
cd "$(dirname "$0")/.."

ISOLATED=0
if [[ "${1:-}" == "--isolated" ]]; then ISOLATED=1; shift; fi

DB_BACKUP="${1:?usage: restore.sh [--isolated] <db.sql.gz> <filestore.tar.gz>}"
FS_BACKUP="${2:?usage: restore.sh [--isolated] <db.sql.gz> <filestore.tar.gz>}"
[[ -f "$DB_BACKUP" && -f "$FS_BACKUP" ]] || { echo "ERROR: backup files not found" >&2; exit 1; }

set -a; source .env; set +a

if [[ $ISOLATED -eq 1 ]]; then
  echo "==> Isolated restore: starting temporary stack on project name 'glitchtip-restore-test'"
  export COMPOSE_PROJECT_NAME="glitchtip-restore-test"
  # Override ports so it never collides with production bindings.
  export GLITCHTIP_BIND_PORT=8010
  docker compose up -d postgres
  docker exec -i "$(docker compose ps -q postgres)" psql -U "$POSTGRES_USER" < <(gunzip -c "$DB_BACKUP")
  docker run --rm -v regemoon-crash-reporting_glitchtip-filestore:/dest -v "$(pwd)":/backup alpine \
    sh -c "rm -rf /dest/* && tar -xzf /backup/$(basename "$FS_BACKUP") -C /dest" || true
  echo "Isolated restore done. Inspect with: docker compose ps / logs"
  echo "Tear down with: COMPOSE_PROJECT_NAME=glitchtip-restore-test docker compose down -v"
  exit 0
fi

read -r -p "This DROPS and replaces the live database and filestore. Type 'restore' to continue: " confirm
[[ "$confirm" == "restore" ]] || { echo "Aborted."; exit 1; }

echo "==> Stopping stack"
docker compose down

echo "==> Restoring PostgreSQL"
docker compose up -d postgres
sleep 5
docker exec -i "$(docker compose ps -q postgres)" psql -U "$POSTGRES_USER" < <(gunzip -c "$DB_BACKUP")

echo "==> Restoring filestore"
docker run --rm \
  -v regemoon-crash-reporting_glitchtip-filestore:/dest \
  -v "$(pwd)":/backup alpine:latest \
  sh -c "rm -rf /dest/* && tar -xzf '/backup/$(basename "$FS_BACKUP")' -C /dest"

echo "==> Starting full stack"
docker compose up -d

echo "Restore complete. Verify: dashboard login, sample issue/event, artifact presence."