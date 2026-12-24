# Backend integration guide (ai-creative-platform bridge reference)

Reference implementation:
`~/projects/ai-gate/ai-creative-platform/backend/bridge/crash_reporting.py`
+ wiring in `server.py` (commit "Bridge crash reporting: Sentry/GlitchTip
integration (Phase 3)", 2026-12-23).

## 1. Dependency

```
sentry-sdk>=2.0   # tested with 3.1.0
```

**sentry-sdk 3.x gotchas** (verified against 3.1.0):

* Removed options raise `TypeError: Unknown option`:
  `send_default_pii`, `profiles_sample_rate`, `enable_metrics`,
  `attach_server_name`. Do not pass them.
* `sentry_sdk.push_scope()` does not exist; use `sentry_sdk.new_scope()`.
* Custom `Transport` instances are ignored by the SDK (events are
  flushed over HTTP on shutdown) — unit tests must assert wiring, not
  captured envelopes.

## 2. Init pattern

```python
sentry_sdk.init(
    dsn=os.environ["BRIDGE_CRASH_DSN"],      # public key; empty => no-op
    environment=...,                          # development/production
    release=f"{service}@{version}",
    traces_sample_rate=0.0,                   # errors only
    before_send=_scrub_event,                 # SEC-02 last gate
    auto_session_tracking=False,
)
```

Init failures are logged and swallowed: a monitoring problem must never
break service startup (backend analogue of AND-09).

## 3. Correlation (COR-01)

* Middleware reads/creates `X-Correlation-ID`, stashes it on
  `request.state`, echoes it on the response.
* Starlette caveat (verified): with `BaseHTTPMiddleware`, when an
  endpoint raises, the registered `@app.exception_handler` runs
  OUTSIDE the middleware chain — the middleware cannot reliably set
  headers or rely on scope tags for error captures. The exception
  handler must resolve the id itself (header → request.state → fresh
  UUID), pass it to `capture_exception(..., correlation_id=cid)` and
  write the echo header on its own JSONResponse.
* `capture_exception` never re-raises; it attaches service tag +
  sanitized context extras on a fresh scope.

## 4. Privacy (SEC-02)

`before_send` scrubber strips query strings from URLs and drops
`query_string`/`data`/`cookies`/`headers` from request payloads.
Request bodies and headers are never attached by the SDK config.

## 5. Verification (2026-12-23)

* Probe endpoint (`BRIDGE_ENABLE_CRASH_PROBE=1`,
  `GET /api/v1/_crash_probe`) returns 500 and produces exactly one
  GlitchTip event with tags:
  `service`, `release`, `environment`, `correlation_id`.
* Inbound `X-Correlation-ID: cor01-e2e-back02-001` → event carries the
  same id; no header → generated UUID4 on both event and response.
* Event request payload: url path only; headers/data/cookies null.