# Regemoon crash-reporting — integration guide for future apps

This guide is the entry point for onboarding a new application (Android,
backend service, or other) onto the Regemoon crash-reporting stack
(self-hosted GlitchTip 7.0.2).

## Stack summary

| Component | Version / value | Location |
|---|---|---|
| GlitchTip | 7.0.2 (pinned image) | `compose.yml`, deployed on 127.0.0.1:8080 (local) |
| PostgreSQL | 18.7-alpine | internal network only |
| Valkey | 9.0.9-alpine | internal network only |
| Org | `regemoon` | created by `scripts/bootstrap-org.sh` |
| Projects | `aigate-android`, `ai-creative-platform-bridge`, `acceptance-tests` | one per app/platform |
| Ingestion DSNs | per project, public keys | `secrets/local-credentials.txt` (local) / secret store (prod) |
| API tokens | `ci-artifact-upload` (write), `agent-readonly` (read) | scoped, secret store |
| MCP | `/mcp`, Streamable HTTP, `GLITCHTIP_ENABLE_MCP=True` | `docs/mcp-configuration.md` |

## Onboarding checklist for a new app

1. **Project + DSN.** Add the project slug to
   `scripts/bootstrap-org.sh` (idempotent) and re-run it; capture the
   new DSN and any scoped token into the secret store.
2. **Client SDK.**
   * Android → follow `integrations/android/README.md`
     (sentry-android 8.69.1, PrivacySanitizer, R8 mapping pipeline).
   * Python backend → follow `integrations/backend/README.md`
     (sentry-sdk, scrubber, correlation middleware).
   * Other platforms → any Sentry-protocol SDK; point it at the project
     DSN. Keep `send_default_pii` off; scrub before send (SEC-02).
3. **Release identity.** Use the consistent release string convention:
   Android `package@versionName+versionCode`, backend
   `service@commit`. Generate the release manifest with
   `scripts/generate-release-manifest.sh` and archive it with the
   artifacts.
4. **Symbols.** Any minified/compiled runtime must upload its mapping/
   symbols via `ci/upload-debug-artifacts/` and a controlled crash must
   verify deobfuscation before promotion (RELEASE_SYMBOLICATION.md).
5. **Correlation.** Emit/propagate `X-Correlation-ID` so client and
   server events are joinable (COR-01).
6. **Agent access.** Read-only MCP token per `docs/mcp-configuration.md`
   and `agent/INVESTIGATION_POLICY.md`.
7. **Acceptance.** Run the relevant rows of `ACCEPTANCE_TESTS.md`
   against the `acceptance-tests` project and record results in
   `ACCEPTANCE_RESULTS.md`.

## Security baseline (do not regress)

* Unauthenticated API/MCP access denied (401) — SEC-01.
* Synthetic credentials scrubbed from events — SEC-02.
* Ingestion + auth rate limits and 40 MB body cap at nginx — SEC-03.
* Read-only agent token; writes rejected server-side — SEC-04.
* DSNs are public ingest keys; API tokens never ship in clients.

## Operations

* Deploy: `scripts/deploy.sh`; health: `scripts/healthcheck.sh`
  (cron example in `scripts/cron/`).
* Backups: `scripts/backup.sh`, restore drill: `scripts/restore.sh`
  (INF-04).
* Retention: `GLITCHTIP_RETENTION_DAYS` / file / release retention in
  `.env` (OPS-02).