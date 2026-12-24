#!/usr/bin/env bash
# Generate the immutable release manifest for an AIGate Android build
# (regemoon crash-reporting design, Phase 4 / RELEASE_SYMBOLICATION.md).
#
# The manifest binds an APK to its exact source revision, version numbers,
# R8 mapping and GlitchTip DIF UUID so an investigator can always join a
# crash event to the binary that produced it. It is written as JSON next to
# the APK plus a .sha256 sidecar, and is intended to be archived together
# with the APK and the mapping file.
#
# Usage:
#   generate-release-manifest.sh <apk-file> <mapping-file> <output-dir> [version_name] [version_code]
#
# Environment overrides:
#   REPO_ROOT      git repo the APK was built from (default: current dir)
#                  — must contain the mapping's source tree.
set -euo pipefail

APK="${1:?usage: generate-release-manifest.sh <apk-file> <mapping-file> <output-dir> [version_name] [version_code]}"
MAPPING="${2:?missing mapping-file}"
OUTDIR="${3:?missing output-dir}"
VERSION_NAME="${4:-unknown}"
VERSION_CODE="${5:-unknown}"
REPO_ROOT="${REPO_ROOT:-$(pwd)}"

[[ -f "$APK" ]] || { echo "APK not found: $APK" >&2; exit 1; }
[[ -f "$MAPPING" ]] || { echo "mapping not found: $MAPPING" >&2; exit 1; }
mkdir -p "$OUTDIR"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GEN_META="$SCRIPT_DIR/generate-sentry-debug-meta.py"

# The GlitchTip DIF UUID must be derived from the INTERMEDIATES mapping
# (the one embedded into the APK's sentry-debug-meta.properties). The
# outputs/ copy has a different pg_map_hash after post-processing.
UUID="$(python3 "$GEN_META" "$MAPPING" "$(mktemp -d)" | tail -1)"

GIT_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
GIT_DIRTY="false"
if [[ -n "$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null)" ]]; then
    GIT_DIRTY="true"
fi
BUILD_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
HOST="$(hostname -f 2>/dev/null || hostname)"

APK_SHA="$(sha256sum "$APK" | awk '{print $1}')"
MAP_SHA="$(sha256sum "$MAPPING" | awk '{print $1}')"
APK_NAME="$(basename "$APK")"
MAP_NAME="$(basename "$MAPPING")"

PACKAGE="${PACKAGE:-com.example.aigate}"
RELEASE="${PACKAGE}@${VERSION_NAME}+${VERSION_CODE}"

MANIFEST="$OUTDIR/release-manifest.json"
python3 - "$MANIFEST" <<EOF
import json, sys
manifest = {
    "schema": "regemoon-release-manifest/1",
    "project": "aigate-android",
    "package": "$PACKAGE",
    "release": "$RELEASE",
    "version_name": "$VERSION_NAME",
    "version_code": "$VERSION_CODE",
    "git": {"commit": "$GIT_SHA", "dirty": $( [[ "$GIT_DIRTY" == "true" ]] && echo True || echo False )},
    "built_at": "$BUILD_TIME",
    "builder_host": "$HOST",
    "artifacts": {
        "apk": {"name": "$APK_NAME", "sha256": "$APK_SHA"},
        "proguard_mapping": {
            "name": "$MAP_NAME",
            "sha256": "$MAP_SHA",
            "dif_uuid": "$UUID",
            "dif_entry": "proguard/$UUID.txt",
        },
    },
    "glitchtip": {
        "org": "regemoon",
        "project": "aigate-android",
        "upload": "scripts/upload-proguard-mapping.sh",
    },
}
json.dump(manifest, open(sys.argv[1], "w"), indent=1)
print(sys.argv[1])
EOF

sha256sum "$MANIFEST" > "$MANIFEST.sha256"

echo "release manifest: $MANIFEST"
echo "  release:  $RELEASE"
echo "  git:      $GIT_SHA (dirty=$GIT_DIRTY)"
echo "  dif uuid: $UUID"
echo "  apk sha:  $APK_SHA"
echo "Sidecar checksum: $MANIFEST.sha256"