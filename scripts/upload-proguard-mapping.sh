#!/usr/bin/env bash
# Upload an R8/ProGuard mapping file to GlitchTip as a debug information
# file (DIF) so crash events carrying the matching ProGuard UUID get their
# stack traces deobfuscated server-side.
#
# The GlitchTip /files/dsyms/ endpoint only accepts a ZIP whose entries are
# named proguard/<uuid>.txt (any other entry, including a directory entry,
# is rejected with HTTP 400). This script builds that ZIP programmatically
# (no `zip` CLI directory entries) and POSTs it with an API token.
#
# Usage:
#   upload-proguard-mapping.sh <mapping-file> [--project aigate-android]
#
# Environment:
#   GLITCHTIP_URL      base URL (default http://127.0.0.1:8080)
#   GLITCHTIP_TOKEN    API token with project:write (ci-artifact-upload)
set -euo pipefail

MAPPING="${1:?usage: upload-proguard-mapping.sh <mapping-file>}"
PROJECT="aigate-android"
ORG="regemoon"
if [[ "${2:-}" == "--project" ]]; then PROJECT="${3:?--project requires a value}"; fi
if [[ "${4:-}" == "--org" ]]; then ORG="${5}"; fi

GLITCHTIP_URL="${GLITCHTIP_URL:-http://127.0.0.1:8080}"
TOKEN_FILE="${TOKEN_FILE:-$(dirname "$0")/../secrets/local-credentials.txt}"
if [[ -z "${GLITCHTIP_TOKEN:-}" ]]; then
    GLITCHTIP_TOKEN=$(grep -A1 "ci-artifact-upload" "$TOKEN_FILE" | tail -1 | tr -d '[:space:]')
fi
[[ -n "${GLITCHTIP_TOKEN:-}" ]] || { echo "no ci-artifact-upload token found" >&2; exit 1; }

# UUID comes from the mapping header R8 emits: '# pg_map_hash: SHA-256 <hex>'
# is the content hash the official sentry-android-gradle-plugin turns into
# the debug UUID... but the DIF debug_id must be the UUID stored in
# sentry-debug-meta.properties. Simplest correct source: derive it with the
# same generator script used at build time.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UUID=$(python3 "$SCRIPT_DIR/generate-sentry-debug-meta.py" "$MAPPING" "$(mktemp -d)" | tail -1)
[[ "$UUID" =~ ^[0-9a-f-]{36}$ ]] || { echo "could not derive UUID from $MAPPING" >&2; exit 1; }
echo "ProGuard UUID: $UUID"

TMPZIP=$(mktemp /tmp/proguard-dif.XXXXXX.zip)
trap 'rm -f "$TMPZIP"' EXIT
python3 - "$MAPPING" "$TMPZIP" "$UUID" <<'PY'
import sys, zipfile
mapping, out, uuid = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    z.write(mapping, f"proguard/{uuid}.txt")
PY

echo "Uploading to $GLITCHTIP_URL/api/0/projects/$ORG/$PROJECT/files/dsyms/"
RESP=$(curl -sS -w '\n%{http_code}' -X POST \
    -H "Authorization: Bearer $GLITCHTIP_TOKEN" \
    -F "file=@$TMPZIP" \
    "$GLITCHTIP_URL/api/0/projects/$ORG/$PROJECT/files/dsyms/")
CODE="${RESP##*$'\n'}"
BODY="${RESP%$'\n'*}"
echo "HTTP $CODE: $BODY"
[[ "$CODE" == "200" || "$CODE" == "201" ]] || exit 1
echo "$BODY" | python3 -c 'import json,sys; [print(f"DIF id={d[\"id\"]} debug_id={d[\"debugId\"]} size={d[\"size\"]}") for d in json.load(sys.stdin)]' 2>/dev/null || true