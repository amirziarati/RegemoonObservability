# Shared proxy parameters for the GlitchTip vhost.
# Install: sudo cp nginx/proxy-params.glitchtip.inc /etc/nginx/snippets/
#
# GlitchTip (granian) reads X-Forwarded-* when behind a proxy. PROXY_ENV
# stays False; Django uses its own forwarding handling for ALLOWED_HOSTS.

proxy_pass http://glitchtip;
proxy_http_version 1.1;
proxy_set_header Host $host;
proxy_set_header X-Real-IP $remote_addr;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Forwarded-Host $host;
proxy_set_header Connection "";

# SDK ingestion uses chunked/buffered requests; keep buffering on upstream
# (recommended by GlitchTip docs) but do not buffer large dashboard uploads
# in memory forever.
proxy_request_buffering on;
proxy_buffering on;
proxy_buffers 16 64k;
proxy_busy_buffers_size 128k;

# MCP uses Streamable HTTP (long-lived POSTs); don't cut them off early.
proxy_read_timeout 120s;
proxy_send_timeout 120s;