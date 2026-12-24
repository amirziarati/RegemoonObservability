# GlitchTip MCP configuration for AI agents (Phase 5)

GlitchTip 7.0.2 exposes a native Streamable HTTP MCP server at `/mcp`
(`GLITCHTIP_ENABLE_MCP=True` is already set in `compose.yml`). Verified
against the local stack on 2026-12-23.

## Endpoint

| Property | Value |
|---|---|
| URL (local) | `http://127.0.0.1:8080/mcp` |
| URL (production) | `https://crash.regemoon.com/mcp` (after nginx TLS vhost install) |
| Transport | Streamable HTTP (MCP `2025-03-26`) |
| Auth | `Authorization: Bearer <API token>` |
| Unauthenticated | HTTP 401 (verified) |

## Available tools (discovered via tools/list, verified)

`list_organizations`, `list_projects`, `list_issues`, `get_issue`,
`get_latest_event`, `get_event`, `get_event_detail`, `update_issue`,
`list_alerts`, `list_monitors`, `list_transaction_groups`,
`get_transaction_group`, `list_transaction_spans`, `list_span_groups`,
`detect_n_plus_one`, `get_transaction_trend`, `list_logs`, `get_log`.

## Credentials

Use the **read-only** scoped token (`agent-readonly`: `project:read`,
`event:read`, `org:read`). Values live in the secret store, never in this
repo or in agent prompts. Write attempts with that token are rejected by
the server with `Token lacks required scope` (verified — SEC-04
enforcement works at the token-scope level).

## Goose configuration example

Add to `~/.config/goose/config.yaml` under `extensions:`. The token must
be provided through the `headers` block (or an env indirection if your
Goose version supports it); do not paste it into recipes or prompts.

```yaml
extensions:
  glitchtip:
    enabled: true
    type: streamable_http
    name: glitchtip
    description: Regemoon crash reporting (GlitchTip) — read-only issue/event investigation.
    uri: http://127.0.0.1:8080/mcp
    headers:
      Authorization: Bearer ${GLITCHTIP_AGENT_TOKEN}
    timeout: 300
```

For any other MCP client, the equivalent is a Streamable HTTP server
entry pointing at the same URL with the same bearer header. Do not copy
generic client JSON into an incompatible client without verifying its
schema (AI_AGENT_WORKFLOW.md).

## REST fallback

If MCP is unavailable, the documented REST API works with the same
token: `GET /api/0/projects/{org}/{proj}/issues/`,
`GET /api/0/projects/{org}/{proj}/events/`, etc. (see
`scripts/bootstrap-org.sh` for the API surface used during bootstrap).

## Agent investigation policy

See `agent/INVESTIGATION_POLICY.md` for how agents must treat the data
returned by these tools (untrusted-content rules, read-only default,
escalation path for write operations).