#!/usr/bin/env bash
# CI wrapper: upload the R8 mapping DIF for a freshly built AIGate APK and
# verify the upload landed (regemoon crash-reporting design, Phase 4).
#
# This is the "CI script + docs" deliverable of Phase 4. Wire it into any
# pipeline step that runs after assembleRelease/assembleDevDebug and before
# release promotion (RELEASE_SYMBOLICATION.md step 5-7). The script exits
# non-zero when the mapping cannot be uploaded, so the pipeline blocks
# promotion on failure, as the design requires.
#
# Usage:
#   ci/upload-debug-artifacts/upload-android-mapping.sh \
#       <mapping-file> [--project aigate-android]
#
# Environment:
#   GLITCHTIP_URL    base URL (default http://127.0.0.1:8080)
#   GLITCHTIP_TOKEN  API token with project:write; when unset the wrapper
#                    falls back to secrets/local-credentials.txt next to
#                    the repo (local testing only — use a secret store in CI).
set -euo pipefail

MAPPING="${1:?usage: upload-android-mapping.sh <mapping-file> [--project slug]}"
shift || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPLOAD="$SCRIPT_DIR/../../scripts/upload-proguard-mapping.sh"

"$UPLOAD" "$MAPPING" "$@"

# Verify: list DIFs for the project and confirm the new one is present.
# Derive the UUID the same way the uploader does.
UUID="$(python3 "$SCRIPT_DIR/../../scripts/generate-sentry-debug-meta.py" \
    "$MAPPING" "$(mktemp -d)" | tail -1)"
ORG="regemoon"
PROJECT="aigate-android"
if [[ "${1:-}" == "--project" ]]; then PROJECT="${2:-aigate-android}"; fi
if [[ "${3:-}" == "--org" ]]; then ORG="${4:-regemoon}"; fi

GLITCHTIP_URL="${GLITCHTIP_URL:-http://127.0.0.1:8080}"
TOKEN_FILE="${TOKEN_FILE:-$(dirname "$0")/../../secrets/local-credentials.txt}"
if [[ -z "${GLITCHTIP_TOKEN:-}" ]]; then
    GLITCHTIP_TOKEN=$(grep -A1 "ci-artifact-upload" "$TOKEN_FILE" | tail -1 | tr -d '[:space:]')
fi

code="$(curl -s -o /tmp/regemoon-difs.json -w '%{http_code}' \
    -H "Authorization: Bearer $GLITCHTIP_TOKEN" \
    "$GLITCHTIP_URL/api/0/projects/$ORG/$PROJECT/files/dsyms/")"
if [[ "$code" != "200" ]]; then
    echo "ERROR: could not list DIFs (HTTP $code); upload unverified" >&2
    exit 1
fi
if grep -q "$UUID" /tmp/regemoon-difs.json; then
    echo "VERIFIED: DIF proguard/$UUID.txt present in $ORG/$PROJECT"
else
    echo "ERROR: DIF proguard/$UUID.txt NOT found in $ORG/$PROJECT after upload" >&2
    exit 1
fi