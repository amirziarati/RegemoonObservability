# Android integration guide (AIGate reference implementation)

Reference: `~/projects/ai-gate/worktrees/AIGate-glitchtip-crash`
(branch `glitchtip-crash-reporting`). This is the pattern any future
Android app should follow to join the Regemoon crash-reporting system.

## 1. Dependencies

```toml
# gradle/libs.versions.toml
sentry = "8.69.1"   # io.sentry:sentry-android (+ sentry-android-ndk for native)
```

```kotlin
// app/build.gradle.kts
implementation("io.sentry:sentry-android:8.69.1")
implementation("io.sentry:sentry-android-ndk:8.69.1")
```

## 2. DSN and release injection (no hardcoded secrets)

The DSN is a public ingest key, but it still differs per environment.
Inject via BuildConfig fields populated from Gradle properties /
environment, never literals in source:

```kotlin
buildConfigField("String", "SENTRY_DSN", "\"${project.findProperty("sentryDsn") ?: ""}\"")
buildConfigField("String", "SENTRY_RELEASE", "\"${project.name}@${versionName}+${versionCode}\"")
```

## 3. CrashReporter facade

Keep app code dependent on a small interface with two implementations:

* `SentryCrashReporter` — real reporting (used when a DSN is present).
* `NoOpCrashReporter` — no-op; used when the DSN is empty or consent is
  not granted (AND-09/AND-10 pattern).

Wire through Hilt (`CrashReporterModule`). Initialize Sentry once in
`Application.onCreate` behind the facade.

## 4. Privacy (SEC-02)

* `PrivacySanitizer` scrubs messages/threads before capture: strip
  query strings, emails, phone-like digits, tokens.
* `sendDefaultPii` stays false; no request/body capture.
* Respect user consent: if consent is revoked, switch to NoOp and clear
  the stored events (offline buffering must not outlive consent).

## 5. R8 / minification and deobfuscation (AND-05)

* Minify release builds (`isMinifyEnabled = true`).
* The Sentry Gradle plugin is published to the Gradle Plugin Portal
  only; this project instead generates `sentry-debug-meta.properties`
  with `scripts/generate-sentry-debug-meta.py` (byte-compatible UUID
  derivation: `# pg_map_hash` header → `UUID.nameUUIDFromBytes`).
* The generated file must land in APK `assets/` so the SDK picks it up
  via `AssetsDebugMetaLoader`.
* **UUID source of truth: the intermediates mapping**
  (`build/intermediates/mapping/<variant>/minify<Variant>WithR8/mapping.txt`).
  The outputs copy has a different `pg_map_hash` and will not match.
* Keep rules: `-keep,allowobfuscation` for probe classes you want in
  stack traces but renamed; standard Sentry model keep rules otherwise.
* Upload the mapping DIF in CI:
  `ci/upload-debug-artifacts/upload-android-mapping.sh <intermediates-mapping>`.

## 6. Acceptance test hooks (debug builds only)

`CrashTestReceiver` (debug source set) + `ObfProbe` allow triggering
handled/fatal/obfuscated exceptions via adb:

```sh
adb shell am broadcast -n com.example.aigate/.crash.CrashTestReceiver --es mode obf
```

Do NOT gate these on `BuildConfig.DEBUG` when a deob probe build runs
R8 in non-debuggable mode (`-PforceR8ReleaseMode=true`); the debug
source-set exclusion is the production guard.

## 7. Correlation (COR-01)

Send `X-Correlation-ID: <uuid>` on backend API calls (Retrofit
interceptor). The backend echoes and tags it, so an Android event and
the corresponding backend event are joinable on one id.

## 8. Verified results (2026-12-23, emulator)

* Events reach GlitchTip `regemoon/aigate-android` with
  service/release/environment tags.
* Obfuscated-frame crash deobfuscated server-side:
  `ci1.a` → `ObfProbe.kt:33 build`, `CrashTestReceiver.kt:66 onReceive`
  (DIF UUID `59d566d2-7569-3426-9a31-ecd10fcc6baf`, DIF id 6).