#!/usr/bin/env bash
# Back up GlitchTip: PostgreSQL dump + filestore volume (debug artifacts).
#
# Usage:
#   scripts/backup.sh [destination-dir]     # default: ./backups/
#
# Output: <dest>/glitchtip-<UTC timestamp>.sql.gz and filestore-<ts>.tar.gz
# Keep off-host copies (rsync/rclone/encrypted media). Encryption of the
# destination is the operator's responsibility (see docs/security.md).
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="${1:-$(pwd)/backups}"
mkdir -p "$DEST"
TS="$(date -u +%Y%m%dT%H%M%SZ)"

# Load DB settings from .env
set -a; source .env; set +a

GT_CONTAINER="$(docker compose ps -q glitchtip)"
PG_CONTAINER="$(docker compose ps -q postgres)"
[[ -n "$GT_CONTAINER" && -n "$PG_CONTAINER" ]] || { echo "ERROR: stack not running" >&2; exit 1; }

echo "==> Dumping PostgreSQL"
docker exec "$PG_CONTAINER" pg_dumpall -U "$POSTGRES_USER" | gzip > "$DEST/glitchtip-db-${TS}.sql.gz"

echo "==> Archiving filestore volume (debug artifacts/sourcemaps)"
docker run --rm \
  -v regemoon-crash-reporting_glitchtip-filestore:/source:ro \
  -v "$DEST":/dest \
  alpine:latest \
  tar -czf "/dest/filestore-${TS}.tar.gz" -C /source .

echo "==> Verifying archive integrity"
gzip -t "$DEST/glitchtip-db-${TS}.sql.gz"
gzip -t "$DEST/filestore-${TS}.tar.gz"

echo "Backup complete:"
ls -lh "$DEST" | grep "$TS"
echo "Restore with scripts/restore.sh <backup-prefix> (see docs for procedure)."