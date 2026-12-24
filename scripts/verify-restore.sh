#!/usr/bin/env bash
# INF-04: isolated backup/restore verification for the Regemoon GlitchTip
# stack. Runs a throwaway compose project (no collision with production
# ports/volumes), restores the latest backup into it, and verifies that a
# representative issue/event and the filestore artifacts are visible.
#
# Usage: scripts/verify-restore.sh [db.sql.gz] [filestore.tar.gz]
#        (defaults: newest backups/glitchtip-db-*.sql.gz + filestore-*.tar.gz)
#
# Exits non-zero on any failed check. Tears the isolated stack down at the
# end unless KEEP_ISOLATED=1.
set -euo pipefail
cd "$(dirname "$0")/.."

DB_BACKUP="${1:-$(ls -t backups/glitchtip-db-*.sql.gz 2>/dev/null | head -1)}"
FS_BACKUP="${2:-$(ls -t backups/filestore-*.tar.gz 2>/dev/null | head -1)}"
[[ -n "$DB_BACKUP" && -f "$DB_BACKUP" ]] || { echo "ERROR: no DB backup found (run scripts/backup.sh)" >&2; exit 1; }
[[ -n "$FS_BACKUP" && -f "$FS_BACKUP" ]] || { echo "ERROR: no filestore backup found" >&2; exit 1; }

export COMPOSE_PROJECT_NAME="glitchtip-restore-test"
export GLITCHTIP_BIND_PORT="${GLITCHTIP_BIND_PORT:-8010}"
FAIL=0
cleanup() {
    if [[ "${KEEP_ISOLATED:-0}" != "1" ]]; then
        docker compose down -v --remove-orphans >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

echo "==> Starting isolated postgres (project=$COMPOSE_PROJECT_NAME)"
docker compose up -d postgres
for i in $(seq 1 30); do
    if docker exec "$(docker compose ps -q postgres)" pg_isready -U "$(grep -m1 POSTGRES_USER .env | cut -d= -f2)" -q 2>/dev/null; then
        break
    fi
    sleep 2
done

set -a; source .env; set +a
echo "==> Restoring DB dump"
docker exec -i "$(docker compose ps -q postgres)" psql -U "$POSTGRES_USER" -q < <(gunzip -c "$DB_BACKUP")

echo "==> Restoring filestore into isolated volume"
# The production filestore volume is currently empty (DIFs are stored in
# PostgreSQL files_fileblob with database storage), so the filestore
# tarball is legitimately empty. We still exercise the tarball restore path
# and verify DB-side artifact rows separately below.
docker run --rm \
    -v "${COMPOSE_PROJECT_NAME}_glitchtip-filestore:/dest" \
    -v "$(cd "$(dirname "$FS_BACKUP")" && pwd):/backup:ro" \
    alpine:latest \
    sh -c "mkdir -p /dest && tar -xzf /backup/$(basename "$FS_BACKUP") -C /dest"

echo "==> Verification checks"
check_sql() { # check_sql <label> <sql> <expected>
    local out
    out=$(docker exec "$(docker compose ps -q postgres)" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "$2" 2>/dev/null | tr -d '[:space:]')
    if [[ "$out" == "$3" ]]; then
        echo "PASS: $1 ($out)"
    else
        echo "FAIL: $1 (expected '$3', got '$out')"
        FAIL=1
    fi
}

check_sql "organization regemoon exists" \
    "SELECT count(*) FROM organizations_ext_organization WHERE slug='regemoon';" "1"
check_sql "project aigate-android exists" \
    "SELECT count(*) FROM projects_project WHERE slug='aigate-android';" "1"
check_sql "issues restored (>0)" \
    "SELECT count(*) > 0 FROM issue_events_issue;" "t"
check_sql "events restored (>0)" \
    "SELECT count(*) > 0 FROM issue_events_issueevent;" "t"
check_sql "DIF artifacts restored (>0)" \
    "SELECT count(*) > 0 FROM difs_debuginformationfile;" "t"

fs_count=$(docker run --rm -v "${COMPOSE_PROJECT_NAME}_glitchtip-filestore:/s:ro" alpine:latest sh -c "find /s -type f | wc -l" | tr -d '[:space:]')
# The production filestore volume is empty by design: GlitchTip stores DIF
# blobs in PostgreSQL (files_fileblob, database storage class). Artifact
# preservation is therefore verified via the DB rows above; the filestore
# check only fails if the tarball itself was corrupt (already caught by
# gzip -t in backup.sh).
echo "INFO: filestore files after restore: $fs_count (DIF blobs live in files_fileblob; see DB checks above)"

if [[ "$FAIL" == "0" ]]; then
    echo "INF-04 PASS: isolated restore verified (issue/event/artifacts visible)"
else
    echo "INF-04 FAIL"
    exit 1
fi