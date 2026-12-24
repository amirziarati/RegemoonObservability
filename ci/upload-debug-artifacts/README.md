# CI integration — debug artifact upload (Phase 4)

This directory contains the CI-facing wrapper used by release pipelines
to upload R8/ProGuard mapping debug information files (DIFs) to
GlitchTip and verify the upload (RELEASE_SYMBOLICATION.md steps 5–7).

## Files

| File | Purpose |
|---|---|
| `upload-android-mapping.sh` | Wrapper: uploads a mapping DIF via `scripts/upload-proguard-mapping.sh`, then verifies the DIF is listed for the project. Non-zero exit blocks promotion on failure. |
| `github-actions/android-mapping-upload.yml.example` | Example GitHub Actions job wiring (self-hosted runner). |
| `gitlab-ci/.gitlab-ci.yml.example` | Example GitLab CI job wiring. |

## Pipeline contract

1. Build the release candidate (minified; R8 mapping produced).
2. **Always use the intermediates mapping** —
   `app/build/intermediates/mapping/<variant>/minify<Variant>WithR8/mapping.txt`.
   The `outputs/mapping` copy is post-processed and carries a different
   `pg_map_hash`, hence a different DIF UUID that will never match the
   UUID embedded in the APK (verified failure mode, 2026-12-23).
3. Run `ci/upload-debug-artifacts/upload-android-mapping.sh <mapping>`;
   it exits non-zero if the upload fails or the DIF is not found
   afterwards. The pipeline must block release promotion on that exit.
4. Generate the release manifest
   (`scripts/generate-release-manifest.sh`) and archive it with the APK
   and mapping. The manifest records the DIF UUID, artifact SHA-256s and
   the git commit.
5. Verify end-to-end with a controlled crash from the minified build:
   the event must show original file/function names (AND-05 procedure).

## Credentials

CI must use a dedicated least-privilege token (`ci-artifact-upload`:
`project:read`, `project:write`, `project:releases`) from the CI secret
store, exported as `GLITCHTIP_TOKEN`. The scripts fall back to
`secrets/local-credentials.txt` only for local testing.

## Failure behavior

On missing mappings GlitchTip retains the raw event with obfuscated
frames and (per RELEASE_SYMBOLICATION.md) shows an explicit diagnostic.
CI must alert and block promotion when the upload fails — never proceed
on a best-effort upload.