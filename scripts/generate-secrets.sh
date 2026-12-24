#!/usr/bin/env bash
# Generate a .env file from .env.example with fresh random secrets.
# Refuses to overwrite an existing .env. Run once on the deployment host.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -f .env ]]; then
  echo "ERROR: .env already exists; refusing to overwrite." >&2
  exit 1
fi

[[ -f .env.example ]] || { echo "ERROR: .env.example missing" >&2; exit 1; }

cp .env.example .env
chmod 600 .env

SECRET_KEY="$(python3 -c 'import secrets; print(secrets.token_urlsafe(64))')"
POSTGRES_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
VALKEY_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"

# Portable in-place substitution (no sed -i portability issues).
python3 - "$SECRET_KEY" "$POSTGRES_PASSWORD" "$VALKEY_PASSWORD" <<'EOF'
import sys
secret_key, pg_pass, vk_pass = sys.argv[1:4]
with open('.env') as f:
    content = f.read()
content = content.replace('SECRET_KEY=\n', f'SECRET_KEY={secret_key}\n')
content = content.replace('POSTGRES_PASSWORD=\n', f'POSTGRES_PASSWORD={pg_pass}\n')
content = content.replace('VALKEY_PASSWORD=\n', f'VALKEY_PASSWORD={vk_pass}\n')
with open('.env', 'w') as f:
    f.write(content)
EOF

echo "Wrote .env with fresh secrets (chmod 600)."
echo "Next: edit .env (domain, email), then run scripts/deploy.sh"