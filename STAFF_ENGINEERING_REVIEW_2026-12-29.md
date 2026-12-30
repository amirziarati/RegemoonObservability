# Staff Engineering Review — `crash_reporting/regemoon-observability`

**Date:** 2026-12-29 (review executed 2026-12-30)
**Scope:** GlitchTip design package at `~/projects/crash_reporting/` and its
implementation at `regemoon-observability/` (compose, scripts, nginx, CI,
agent policy, docs). 28 tracked files, ~1.5k LOC of scripts/config plus ~850
lines of group design docs.
**Method:** static review + **read-only** live verification of the running
stack. No code, config, container or service was modified (§7).

---

## Verdict

| Area | Grade | Note |
|---|---|---|
| Architecture & version pinning | **A** | Pinned images, private DB/cache network, sane sizing |
| Security posture (app config) | **A−** | Registration/org-creation off, least-privilege tokens, enforcement verified |
| Secrets hygiene | **A** | `.env`/`secrets/`/`backups/` gitignored *and* untracked; `0600` |
| Agent/telemetry guardrails | **A** | `agent/INVESTIGATION_POLICY.md` is the best artifact of its kind in this corpus |
| Symbolication / release chain | **A−** | UUID derivation traced to plugin source; traps documented as verified failures |
| Documentation accuracy | **C** | Contradicts the deployed reality it governs (C-3, C-9) |
| **Backup / restore** | **D** | The one capability you only test when you need it is broken twice (C-1, C-2) |
| **Ops scripts overall** | **C+** | `verify-restore.sh` right, `restore.sh` wrong; nothing schedules backups |
| **Overall** | **B−** | Design and guardrails are excellent; the recovery path and port wiring are not |

Fixing C-1, C-2 and C-3 is roughly ten lines of change and moves this repo to
**A−**. They are not stylistic: two are data-loss/recovery failures, one sends
production crash traffic into a different application.

---

## 0. Repo topology and decision record

- `~/projects/crash_reporting/` is **not a git repository** (verified
  `git rev-parse` → fatal). The 14 group Markdown files (851 lines) are
  unversioned — no history, no diff, no rollback on a package that defines a
  production deployment.
- `regemoon-observability/` is its own repo: one commit `790d766` ("full
  implementation, phases 0-6"), branch `master`, **no remote**, clean tree.
  The only git-tracked artifact in this group. A single-commit, remote-less
  repo is one `git clean`/disk event from being unrecoverable — the same
  single-copy risk as its backups (C-4).
- Live deployment (verified 2026-12-30, read-only): three containers healthy,
  `restart=0`, `glitchtip:8000 → 0.0.0.0:8080`, `/_health/` 200, `/` 200,
  `/api/0/` 200, signup 404, login 200. DB holds 13 issues / 42 events / 7
  DIFs / 7 `files_fileblob` rows, 25 MB. Production `glitchtip-filestore`
  volume contains **0 files (4.0K)**.
- No GlitchTip vhost present in `/etc/nginx/sites-enabled` (verified) — the
  nginx defects in C-3 are latent, not live.

---

## 1. Headline: the restore path does not restore

`ACCEPTANCE_RESULTS.md:12` records **INF-04 ✅ "Restore isolated backup"**.
Two findings below mean that ✅ describes `verify-restore.sh` (which is
correct) and *not* `restore.sh`, the script an operator would actually reach
for in an incident. Neither defect is hypothetical; C-2 was reproduced.

### C-1 `restore.sh --isolated` deletes the **production** filestore volume — Critical

`scripts/restore.sh:23-34` is the `--isolated` branch. It correctly switches
the compose project (line 25, `COMPOSE_PROJECT_NAME="glitchtip-restore-test"`)
and port (line 27), then:

```sh
restore.sh:30-31
docker run --rm -v regemoon-crash-reporting_glitchtip-filestore:/dest -v "$(pwd)":/backup alpine \
  sh -c "rm -rf /dest/* && tar -xzf /backup/$(basename "$FS_BACKUP") -C /dest" || true
```

The volume name is **hardcoded to the production project** (`compose.yml:14`
is `name: regemoon-crash-reporting`; verified: that is the live volume
namespace, and `docker volume ls` shows exactly one filestore volume). So the
flag whose name promises isolation runs `rm -rf /dest/*` against production
artifact storage — and `|| true` means even a failed restore reports success.

Confirmed the intended fix exists and works:
`scripts/verify-restore.sh:49` uses `-v "${COMPOSE_PROJECT_NAME}_glitchtip-filestore:/dest"`,
plus `:ro` on the source mount (`:50`) and `mkdir -p /dest` (`:52`). Verified
by `docker compose config` that overriding the project name does relocate all
three volumes (`glitchtip-restore-test_{glitchtip-filestore,postgres-data,valkey-data}`),
so the interpolated form is correct.

**Blast radius today:** limited to nothing, because the production filestore
volume is empty — DIF blobs live in PostgreSQL (`files_fileblob`, verified 7
rows), and `IMPLEMENTATION_REPORT.md:96-97` says so. That is luck, not a
control: `compose.yml:97` mounts `glitchtip-filestore:/code/filestore`, which
is GlitchTip's media root. The moment the instance holds real file-backed
uploads (attachments, replay, future non-DB storage class) — or the moment
anyone trusts this script after such a change — `--isolated` destroys them,
silently, and says "Isolated restore done."

**Also in this branch:** no `trap` cleanup (contrast `verify-restore.sh:23-28`),
so the throwaway stack and its volumes are left running for the next agent to
inherit, and the teardown hint at `:33` requires re-exporting the project name.

### C-2 `restore.sh` never restores a populated database, yet exits 0 — Critical

Both branches are documented as destructive replacements —
`restore.sh:7` "drops the current database", `:37` "This **DROPS** and replaces
the live database and filestore" — but there is **no `DROP`, `DELETE` or
`REINDEX` anywhere** in `restore.sh` or `backup.sh` (verified by grep; only the
two comment/prompt lines match). It is an append-restore: `psql … < dump`.

Reproduced on `postgres:18.7-alpine` in a throwaway container (created and
removed by this review; no port published, no project volume touched):

| Test | Result |
|---|---|
| `pg_dumpall \| gzip` of a populated DB, restored onto that same populated DB, **as `restore.sh` does** | **exit code 0**, with **5 `ERROR` lines swallowed** (`role "postgres" already exists`, `database "glitchtip" already exists`, `relation … already exists`, duplicate-key) |
| Identical restore with `-v ON_ERROR_STOP=1` | **exit code 3** — the failure is surfaced |
| Schema drift: dump from a newer schema (3 columns) restored onto older live schema (2 columns) | **exit code 0**, 1 error swallowed, **0 backup rows landed, the stale live row retained** |

That last row is the incident scenario: the operator runs `restore.sh`, it
prints `Restore complete.` (`:57`), and the data is still the corrupted/lost
data. `set -euo pipefail` at `:11` cannot help — `psql` genuinely succeeded.

The repo's own design doc anticipated exactly this and the implementation of
its warning is what fails: `DEPLOYMENT_OPERATIONS.md:72` — "Test restoration
with an isolated instance … **A successful backup command is not proof of
recovery.**"

Fix (both branches, `restore.sh:29` and `:46`): `-v ON_ERROR_STOP=1`, plus an
explicit `DROP DATABASE IF EXISTS … ; CREATE DATABASE …` (or restore into a
fresh DB name and swap) so the stated semantics match the code and any error
aborts instead of continuing.

### C-3 the nginx vhost proxies to port 8000 — which is reserved for a different app — High

```
nginx/glitchtip.conf:20-24   # Upstream: glitchtip published on 127.0.0.1 only (see compose.yml).
                             upstream glitchtip { server 127.0.0.1:8000; keepalive 32; }
compose.yml:103              - "${GLITCHTIP_BIND_ADDR:-0.0.0.0}:${GLITCHTIP_BIND_PORT:-8000}:8000"
.env                         GLITCHTIP_BIND_PORT=8080   (verified live: 8000/tcp -> 0.0.0.0:8080)
```

The comment is wrong on both assertions — the published address is `0.0.0.0`,
not `127.0.0.1`, and the host port is **8080**, not 8000. Per
`~/projects/PORT_DIRECTORY.md`, **8000 is reserved for the AIGate bridge and
must not be reassigned** (it is currently held by the NOCA
`computer_controller`). Following the documented install steps at
`glitchtip.conf:3-6` therefore points the crash-reporting vhost — including
SDK ingestion and the MCP endpoint — at an unrelated application, and the
`certbot` line at `:9` would attempt Let's Encrypt issuance for the
placeholder domain `crash.regemoon.example`.

Second defect in the same install path: `glitchtip.conf:78` and `:85` do
`include snippets/proxy-params.glitchtip.inc;`, but the file ships at
`nginx/proxy-params.glitchtip.inc` (not `nginx/snippets/`), and
`.gitignore:5` excludes `nginx/snippets/`. The three-line install fails at
`sudo nginx -t`, so an operator will most plausibly "fix" it by editing the
include away — losing the proxy headers, buffering and MCP timeouts that the
snippet exists to provide. The snippet itself is good work
(`proxy-params.glitchtip.inc:7-26`: forwarded headers, `Connection ""` for
keepalive, ingestion-appropriate buffering, 120s timeouts for Streamable HTTP
MCP).

Fix: read the port from one place (`map`/variable or a documented
`sed`-template step keyed to `GLITCHTIP_BIND_PORT`), correct the comment, and
make the install instruction copy the snippet into `snippets/` (or include it
by repo-relative path).

### C-4 nothing produces backups, and the one backup carries role hashes — High

`backup.sh` is sound in what it does (dump → gzip → filestore tar → `gzip -t`
integrity verification at `:34-36`), but:

- **Nothing schedules it.** `crontab -l` → "no crontab for amirziarati";
  `systemctl --user list-timers` → only `launchpadlib-cache-clean.timer`; no
  relevant `/etc/cron.d` entry. The schedule exists only as a comment in
  `scripts/cron/healthcheck-cron.example:5-6`. Result verified: `backups/`
  holds exactly **one** set, `20261224T000805Z` (7 days old at review time).
- **`pg_dumpall`, not `pg_dump`** (`backup.sh:25`) → the dump embeds
  `CREATE ROLE … PASSWORD` (censitively verified: 1 `CREATE ROLE`, 1
  `CREATE DATABASE`, 3 `\connect`; values not read or printed). Exposure of a
  backup file therefore exposes DB credentials *and* yields a restorable
  whole-cluster script rather than one database.
- **No rotation or pruning anywhere** (verified — no `find -mtime`/`rm` in
  `backup.sh`); a nightly run grows unbounded on the same disk it backs up.
- **No off-host copy.** `backup.sh:8` "Keep off-host
  (rsync/rclone/encrypted media)" is a comment; `SECURITY_PRIVACY.md:25`
  ("encrypt backup media … include backups in retention/deletion policy") and
  `DEPLOYMENT_OPERATIONS.md:71` ("Maintain off-host copies") are unimplemented.
  Single copy, on-host, unencrypted, unpruned, unstored — for the system that
  holds the crash history.
- `backup.sh:40` misdescribes the interface: "Restore with
  `scripts/restore.sh <backup-prefix>`" — `restore.sh:17-18` takes **two**
  arguments (db **and** filestore), no prefix.

### C-5 documentation contradicts the deployed system — Medium

Three statements that will misdirect the next agent:

1. `README.md:3` "This is an implementation specification, **not a deployed
   system**" and `:27` "**No production** domains, accounts or services have
   been created" — vs `PROGRESS.md:22-33` Phase 1 "deployed and verified
   locally", and a live healthy stack verified this review. `README.md:11-21`
   is the mandated reading order, so the *first* thing a newcomer reads is the
   wrong operational status.
2. `ACCEPTANCE_RESULTS.md:29` **OPS-01 ✅ "Healthcheck + cron"**, evidence
   `scripts/cron/healthcheck-cron.example`. The cron is not installed (see
   C-4), so the honest mark is ⚠️ — and this is the ledger `AGENTS.md:17`
   designates as live status.
3. `ACCEPTANCE_RESULTS.md:12` INF-04 ✅ (see §1) and `:39` "nginx TLS vhost:
   template + rate limits ready" — "ready" silently means "would misfire" per
   C-3.

### C-6 plaintext HTTP dashboard/API/MCP on `0.0.0.0`, firewall state unverifiable — Medium

`docker port` → `8000/tcp -> 0.0.0.0:8080`; `ss` → `0.0.0.0:8080` LISTEN;
global interface `10.0.0.128/24` plus WireGuard `10.8.0.1/24`. So the
dashboard, API and MCP are reachable in **plaintext** across the LAN and the
VPN. `ALLOWED_HOSTS` includes `crash.regemoon.example` and `10.0.0.128`.

This is a *documented* tradeoff (`compose.yml:99-102` explains LAN device
testing and instructs restricting to `127.0.0.1` behind the TLS proxy) and the
ingress surface is DSN-key-only, so severity is Medium rather than High — but
the compensating control (the vhost) is precisely the one that is broken
(C-3), and `SECURE_HSTS_SECONDS=31536000`
(`compose.yml:38`) is being advertised by a plaintext origin. Whether any host
firewall limits the exposure could **not be verified**: `ufw status` and
`iptables -S` both require root, and this review ran read-only under the
no-sudo policy. Treat as unproven, not as safe.

### C-7 dead DIF-summary line masked by `|| true` — Low

`scripts/upload-proguard-mapping.sh:60` pipes the API response into
`python3 -c '… f"DIF id={d[\"id\"]} …"'`. Backslash-escaped quotes inside a
single-quoted shell string are literal to Python → `SyntaxError: unexpected
character after line continuation character` (reproduced, rc=1), silenced by
`2>/dev/null || true`. The upload itself and the real verification
(`ci/upload-debug-artifacts/upload-android-mapping.sh:45-57`) are unaffected,
so this is cosmetic — but the promised "DIF id=…" confirmation never prints,
and the pattern (failure swallowed by `|| true`, cf. C-1) recurs.

Also: the `mktemp /tmp/proguard-dif.XXXXXX.zip` template at `:42` was
suspected and **cleared** — `mktemp` suffixes work; verified it creates
`proguard-dif.XXXXXX.zip` correctly.

### C-8 dangling internal references / no repo README — Low

`compose.yml:3` cites `docs/architecture.md` and `backup.sh:9` cites
`docs/security.md`; **neither exists** (the repo has
`docs/{integration-guide,mcp-configuration}.md`). `DEPLOYMENT_OPERATIONS.md:19-40`
proposes a layout including `README.md`, `agent/mcp-config.example.json`,
`agent/debugging-policy.md`, `integrations/web/`, `integrations/ios/` — none
present, so `integrations/web/README.md:2`-style promises in the design have no
implementation. Two code comments point at documentation that a reader cannot
find.

Positive control: `.env.example` is **key-complete** against `compose.yml`
(verified by diffing every `${VAR}` in compose against the example — zero
missing; only `DEFAULT_FROM_EMAIL` is example-only, and it has a compose
default at `:31`).

### C-9 Postgres data-dir mount is distro-coupled — Low

`compose.yml:59` mounts `postgres-data:/var/lib/postgresql/18/alpine`. That
path is specific to the `postgres:18.7-alpine` image layout. Harmless while
the image is pinned, but a future `18.x`/Debian-based switch yields a container
looking at an empty datadir with the real volume orphaned — indistinguishable
from data loss mid-upgrade. Worth an explicit comment plus a documented
dump-first upgrade step (`DEPLOYMENT_OPERATIONS.md:75` asks for "back up
beforehand" but not for this specific footgun).

### C-10 a live DSN is committed in a tracked doc — Low

`IMPLEMENTATION_REPORT.md:126` prints a full project DSN (32-hex ingest key,
project id 2) in plaintext. DSNs are public-by-design for ingestion, so this is
not an admin credential leak — but it contradicts `agent/INVESTIGATION_POLICY.md:16`
("Never paste them into prompts, recipes, session notes or source control") and
the repo's own "no hardcoded secrets" rule. The correct pattern is already in
the repo: `docs/mcp-configuration.md:48` uses `${GLITCHTIP_AGENT_TOKEN}`
indirection. Recommend replacing the literal with a placeholder in the repro
block. *(Value deliberately not reproduced here.)*

---

## 2. What is genuinely good (verified, not assumed)

- **Secrets hygiene — best in this corpus.** `.gitignore:2-5` covers `.env`,
  `backups/`, `secrets/`, `*.log`; `git ls-files` confirms **none tracked**;
  `.env` and `secrets/local-credentials.txt` both `0600`
  (verified). `generate-secrets.sh` refuses overwrite, `chmod 600`, uses
  `python secrets`. Directly avoids the failure this repo family saw in
  `zealot-deploy` Z7.
- **Network topology.** `postgres`/`valkey` on `internal: true` with **no
  published ports** (`compose.yml:31-33,60-61,68,75-77`); only the app
  publishes. INF-02 as claimed.
- **Pinned images** `glitchtip/glitchtip:7.0.2` (`:86`), `postgres:18.7-alpine`
  (`:52`), `valkey/valkey:9.0.9-alpine` (`:71`) — with an honest
  "verify digest" note at `:87-88`. Contrast `appstore/zealot-deploy` Z2
  (`:latest`).
- **Healthchecks on all three services** with real probes and
  `depends_on: condition: service_healthy` gates (`:62-67,78-83,100-110,90-94`).
- **App security posture:** registration off (`:26`), social signup off
  (`:27`), org creation off (`:28`), HSTS + subdomains (`:38-39`), retention
  90/365/365 (`:41-43`), uptime off (`:35`), deliberately modest
  worker/pool/concurrency sizing (`:45-47`). Live-verified: signup → 404,
  login → 200.
- **Least privilege with server-side enforcement**, not just intent:
  `agent-readonly` = `project:read/event:read/org:read`, `update_issue` →
  `Token lacks required scope` (SEC-04, recorded with evidence at
  `agent/INVESTIGATION_POLICY.md:65`).
- **`agent/INVESTIGATION_POLICY.md`** is the strongest artifact here:
  untrusted-content rules (§2, `:18-34`) that name prompt injection
  explicitly, forbid write actions on the basis of event text, forbid
  executing anything quoted from an event, and require escalation; a
  **verified** baseline with concrete event ids (§4). It matches this group's
  Tier-1 rule and the ai-gate sanitization policy. `ACCEPTANCE_RESULTS.md:28`
  (SEC-05) records an actual injection payload stored as inert data — the test
  was run, not just written.
- **`verify-restore.sh` is the correct template** for C-1: project-interpolated
  volume (`:49`), `:ro` source mount (`:50`), `mkdir -p /dest` (`:52`), `trap`
  cleanup (`:23-28`), and five substantive SQL assertions rather than "exit
  code 0 means healthy" (`:66-75`).
- **Symbolication rigor beyond typical practice.**
  `generate-sentry-debug-meta.py` derives the ProGuard UUID byte-compatibly
  with the official Gradle plugin and documents the algorithm to source level
  (`:9-38`: `# pg_map_hash` marker, Kotlin `substringAfter` semantics, 20-line
  bounded scan, `nameUUIDFromBytes` v3/variant bit-patching at `:76-77`), with
  empty-file and missing-file guards. The **intermediates-vs-outputs mapping
  trap** — the single most common cause of silent deobfuscation failure — is
  recorded as a *verified* failure mode in three independent places
  (`generate-release-manifest.sh:33-35`, `ci/…/README.md:18-22`,
  `gitlab-ci.yml.example:16`). Immutable release manifest binds APK SHA-256 +
  mapping SHA-256 + DIF UUID + git SHA/dirty + builder, with a `.sha256`
  sidecar. The DIF ZIP entry-name constraint (`upload-proguard-mapping.sh:6-9`)
  is documented from a real HTTP 400.
- **CI contract is right:** dedicated least-privilege CI token, secret-store
  guidance, non-zero exit blocks promotion, upload-then-verify-then-list
  (`upload-android-mapping.sh:30-57`), "never proceed on a best-effort upload"
  (`ci/…/README.md:41-45`).
- **Honest ledger discipline:** AND-03/04 ⚠️ with explicit documented
  exceptions, WEB-01/IOS-01 marked N/A rather than quietly passed, deferred
  device matrix named (`ACCEPTANCE_RESULTS.md:15-18,34-43`).
- `healthcheck.sh` **sources `.env`** for its port (correct 8080) and guards
  disk >85% on `/var/lib/docker`. Worth noting: my own early probes hardcoded
  8000 and got connection-refused — **my error, not the script's**; the script
  is right.

---

## 3. Recommended actions

Ordered by consequence. A1–A3 are the whole gap between B− and A−.

| # | Action | Where | Severity | Effort |
|---|---|---|---|---|
| **A1** | Fix `--isolated`: interpolate the volume as `"${COMPOSE_PROJECT_NAME}_glitchtip-filestore"`, mount the backup `:ro`, drop the `|| true`, add `trap … down -v` cleanup like `verify-restore.sh:23-28` | `restore.sh:30-31` | Critical | 4 lines |
| **A2** | Add `-v ON_ERROR_STOP=1` to **both** psql restores and make the documented semantics real: `DROP DATABASE IF EXISTS`/`CREATE DATABASE` (or restore-to-new-name + swap), so a partial restore cannot exit 0 | `restore.sh:29`, `:46` | Critical | 5 lines |
| **A3** | Delete the duplicate isolated path: make `restore.sh --isolated` **call `verify-restore.sh`** rather than reimplement isolation, so there is exactly one correct implementation | `restore.sh:23-34` | High | ~20 lines removed |
| **A4** | Derive the nginx upstream port from `.env`/`GLITCHTIP_BIND_PORT` (template step or documented `sed`), correct the `127.0.0.1:8000` comment, and make the install copy `proxy-params.glitchtip.inc` into `nginx/snippets/` so `nginx -t` passes | `nginx/glitchtip.conf:20-24,78,85`; install lines `3-6` | High | 10 lines |
| **A5** | Install the schedule for real (user unit or cron) for `backup.sh` nightly + `healthcheck.sh` hourly; until then change OPS-01 to ⚠️. Prefer `pg_dump -d "$POSTGRES_DB"` over `pg_dumpall` unless whole-cluster restore is a requirement (removes embedded role hashes) | `scripts/cron/healthcheck-cron.example:5-6` → crontab/systemd; `backup.sh:25` | High | 20 min |
| **A6** | Add rotation (`find -mtime +N -delete`) and an off-host copy step (rclone/restic, encrypted) to `backup.sh`; record the retention location in `DEPLOYMENT_OPERATIONS.md:71` | `backup.sh` | High | 15 lines |
| **A7** | Reconcile docs with the deployed reality: `README.md:3,27` status line, `ACCEPTANCE_RESULTS.md:12,29` marks, and either add `docs/security.md`/`docs/architecture.md` or repoint `compose.yml:3`/`backup.sh:9` at the files that exist | `README.md`, `ACCEPTANCE_RESULTS.md`, `compose.yml:3`, `backup.sh:9` | Medium | 30 min |
| **A8** | Replace the literal DSN at `IMPLEMENTATION_REPORT.md:126` with `<DSN from secrets/local-credentials.txt>`, mirroring `docs/mcp-configuration.md:48` | `IMPLEMENTATION_REPORT.md:126` | Low | 1 line |
| **A9** | Fix or delete the dead DIF-summary line; if kept, use single quotes inside the f-string (or a heredoc). Audit `|| true` usage repo-wide for the same "silently succeeds" class | `upload-proguard-mapping.sh:60` | Low | 2 lines |
| **A10** | Initialize a remote for `regemoon-observability/` (single commit, no remote = single copy of the whole design+ops package) and version the group docs, which currently have no git history at all | repo level | Medium | 10 min |
| **A11** | Comment the Postgres datadir coupling at `compose.yml:59` in the upgrade checklist; add "dump before any postgres image change" to `DEPLOYMENT_OPERATIONS.md:75` | `compose.yml:59` | Low | 2 lines |
| **A12** | Fix `backup.sh:40` restore usage text (two args, not `<backup-prefix>`) | `backup.sh:40` | Low | 1 line |

### Regression tests to add with A1–A3

Per Tier-1 §5 these fixes need tests that fail if reintroduced:

1. **Static guard (cheap, CI-able):** assert no hardcoded
   `regemoon-crash-reporting_` volume name appears in `restore.sh` —
   `! grep -q 'regemoon-crash-reporting_' scripts/restore.sh` — plus assert
   both `psql` invocations carry `ON_ERROR_STOP`.
2. **Real restore test** (the C-2 scenario, in throwaway containers, as run in
   this review): populate a DB, take a `backup.sh`-style dump, mutate live rows,
   restore, and assert the **restored** rows are present — not "exit 0".
   A schema-drift variant must assert non-zero exit.
3. **Isolation test:** create a sentinel file in the production-named volume,
   run `--isolated`, assert the sentinel survives. This fails today.

---

## 4. Verification commands (read-only unless marked)

```sh
# C-1 isolated mode points at the production volume
sed -n '23,34p' scripts/restore.sh              # hardcoded volume, rm -rf, || true
sed -n '48,52p' scripts/verify-restore.sh       # correct ${COMPOSE_PROJECT_NAME}_ + :ro
grep -n '^name:' compose.yml                    # regemoon-crash-reporting
docker volume ls | grep filestore               # exactly one, prod namespace
docker run --rm -v regemoon-crash-reporting_glitchtip-filestore:/s:ro alpine \
  sh -c 'find /s -type f | wc -l'               # 0  -> blast radius today
COMPOSE_PROJECT_NAME=x docker compose config --format json \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["volumes"])'  # volumes do relocate

# C-2 no DROP anywhere; psql swallows errors (create your own throwaway container!)
grep -niE 'drop|delete from' scripts/restore.sh scripts/backup.sh   # comments only
docker run -d --name tmp-pg postgres:18.7-alpine -e POSTGRES_PASSWORD=x -e POSTGRES_DB=glitchtip
docker exec tmp-pg psql -U postgres -d glitchtip -qc "create table t(i int); insert into t values (1);"
docker exec tmp-pg pg_dumpall -U postgres | gzip > /tmp/d.sql.gz
docker exec -i tmp-pg psql -U postgres < <(gunzip -c /tmp/d.sql.gz) >/dev/null 2>&1; echo $?   # 0, errors hidden
docker exec -i tmp-pg psql -v ON_ERROR_STOP=1 -U postgres < <(gunzip -c /tmp/d.sql.gz) >/dev/null 2>&1; echo $?  # 3
docker rm -f tmp-pg

# C-3 port mismatch
sed -n '20,24p' nginx/glitchtip.conf
grep -n 'BIND_PORT\|BIND_ADDR' .env; grep -n '8000}:8000' compose.yml
docker port regemoon-crash-reporting-glitchtip-1                  # 8000/tcp -> 0.0.0.0:8080
grep -n '8000' ~/projects/PORT_DIRECTORY.md
ls /etc/nginx/sites-enabled | grep -i glitchtip                   # absent (latent)
ls nginx/snippets/ 2>&1                                            # missing vs include path

# C-4 backups
ls -l backups/; crontab -l; systemctl --user list-timers --all
gunzip -c backups/glitchtip-db-*.sql.gz | grep -cE 'CREATE ROLE|CREATE DATABASE|\\connect'  # 1/1/3

# C-10 / positives
grep -rnE '[0-9a-f]{32}@' --include='*.md' .. | sed 's/[0-9a-f]\{32\}/<REDACTED>/g'
git ls-files | grep -E '^(\.env|secrets/|backups/)' || echo "no secrets tracked"
stat -c '%a %n' .env secrets/local-credentials.txt                 # 600 / 600
bash scripts/healthcheck.sh                                        # exit 0, HTTP 200 (no writes)
```

**Not executed, deliberately:** `restore.sh` (C-1/C-2 — destructive),
`verify-restore.sh` and `deploy.sh` (start/stop compose projects),
`security-checks.sh` and `smoke-test.sh` (POST test events into the live
projects). `bootstrap-admin.sh`/`bootstrap-org.sh` are reviewed statically only.

### Methodology note

Two findings here are **empirical**, not static reads, and are labelled as
such: the swallowed-error / schema-drift behaviour in C-2 was reproduced in a
throwaway `postgres:18.7-alpine` container created and removed by this review
(no port published, no project volume touched, `docker ps -a` clean
afterwards), and the `mktemp`/f-string behaviours in C-7 were reproduced
locally. Where the repo's own claims were checked against the running system
(healthchecks, ports, row counts, filestore emptiness, permissions, git
tracking, vhost absence), the live result is quoted; where a claim could not be
checked without root (host firewall state, C-6), that is stated as unproven
rather than assumed safe.

---

## 5. Risks

| # | Risk | If untreated |
|---|---|---|
| R1 | Incident-driven use of `restore.sh` during real data loss | Recovery silently fails ("Restore complete.") while data stays lost; C-2 is the failure mode that consumes the incident window |
| R2 | `--isolated` after filestore starts holding real artifacts | Production attachments/uploads deleted, `|| true` hides it; discovered only when symbolication/attachments break |
| R3 | Enabling the nginx vhost as documented | Crash ingestion + MCP proxied into the AIGate/NOCA service on 8000; failed cert issuance for a placeholder domain; possible double-bind conflict on a reserved port |
| R4 | Disk/container loss | One backup set, 7 days old, on-host, unpruned, no off-host copy — plus a single-commit repo with no remote (A10). Crash history and the whole design package are both single-copy |
| R5 | New agent trusts the docs | "not a deployed system" (README) invites re-deploy over a live stack; OPS-01 ✅ hides the missing backup schedule; both are entry-point documents |
| R6 | Postgres image upgrade | C-9 datadir coupling presents as total data loss mid-upgrade |
| R7 | LAN/VPN plaintext exposure | Dashboard/API/MCP unencrypted on `0.0.0.0:8080` with no verifiable host firewall (C-6); tokens cross the wire in clear |
| R8 | Group docs unversioned (A10) | The 851-line design package that governs production has no history, diff or rollback |

---

## 6. Cross-references to sibling reviews

- **`appstore/zealot-deploy` Z2** (`:latest` unpinned) — this repo is the
  counter-example: images pinned with an explicit digest-verify note. Keep that
  discipline when fixing C-9.
- **`appstore/zealot-launcher` D1** — `AIGate/scripts/release-apk.sh:183`
  defaults `ZEALOT_URL` to `http://localhost:8090` (now the NOCA router; Zealot
  lives on 18090). Independent of this repo, but it is the same class of defect
  as C-3: a hardcoded endpoint that silently outlived a port change. Both argue
  for one shared source of truth for host/port facts
  (`~/projects/PORT_DIRECTORY.md`), which C-3 should read from.
- **`appstore/zealot-en-locale` A2** — pin-the-image action; same remediation
  family as this repo's positive control.
- **ai-gate group** — `integrations/android/README.md` and
  `integrations/backend/README.md` are the contract for the
  `glitchtip-crash-reporting` worktrees; their recorded SDK-version gotchas
  (`integrations/backend/README.md:14-22`, `IMPLEMENTATION_REPORT.md:85-96`)
  are verified findings, not speculation, and should be treated as authoritative
  when touching those worktrees.

---

## 7. Read-only statement

No code, configuration, container, volume, service, nginx state, cron, git
history or file outside this review document and `/tmp/goose-temp/` was
modified. No service was restarted, rebound, scaled, created or removed; no
`sudo` was used (root-only checks are reported as unverifiable, C-6); no
deployment, issue-resolution or status mutation was performed. Secrets were
read for key names and structural census only — **no secret value is
reproduced in this document** (C-10 records the committed DSN by location, not
content).

Two transient side effects, both self-contained and reverted:
1. A throwaway `postgres:18.7-alpine` container under a review-specific name
   (no published port, no project volume) was created for the C-2 reproduction
   and **removed**; `docker ps -a` shows no leftover.
2. Test artifacts under `/tmp/goose-temp/` (`net-check.txt`, `compose_vars.txt`,
   `example_keys.txt`, and a since-deleted `pgtest/`); per Rule #2.

Scripts whose behaviour is asserted here but which were **not** run:
`restore.sh`, `verify-restore.sh`, `deploy.sh`, `security-checks.sh`,
`smoke-test.sh`, `bootstrap-*.sh`, `upload-proguard-mapping.sh` (its failure
line was reproduced standalone, not against the live API).

---

## Files reviewed

**Implementation (`regemoon-observability/`):** `compose.yml`, `.env` (keys +
structural, redacted), `.env.example`, `.gitignore`, git state (`ls-files`,
log, remotes, status), `nginx/glitchtip.conf`, `nginx/proxy-params.glitchtip.inc`,
`scripts/{backup,restore,verify-restore,deploy,healthcheck,smoke-test,security-checks,generate-secrets,bootstrap-admin,bootstrap-org,generate-release-manifest,upload-proguard-mapping}.sh`,
`scripts/generate-sentry-debug-meta.py`, `scripts/cron/healthcheck-cron.example`,
`ci/upload-debug-artifacts/{README.md,upload-android-mapping.sh}`,
`ci/…/{github-actions/android-mapping-upload.yml.example,gitlab-ci/gitlab-ci.yml.example}`,
`docs/{integration-guide,mcp-configuration}.md`, `agent/INVESTIGATION_POLICY.md`,
`integrations/{android,backend}/README.md`, `backups/` (sanitized census).

**Group docs:** `README.md`, `AGENTS.md`, `PROGRESS.md`, `ACCEPTANCE_RESULTS.md`,
`IMPLEMENTATION_REPORT.md`, `DEPLOYMENT_OPERATIONS.md`, `SECURITY_PRIVACY.md`,
plus `ARCHITECTURE.md`, `AGENT_IMPLEMENTATION.md` (targeted greps for
ops/backup/pinning claims).

**External facts:** `~/projects/PORT_DIRECTORY.md`, live `docker`
(ps/inspect/port/volume/compose config), `ss`, `ip`, nginx
`sites-enabled`, `crontab`, `systemctl --user list-timers`, GlitchTip HTTP
endpoints (GET only), GlitchTip PostgreSQL (read-only `SELECT count(*)`).
