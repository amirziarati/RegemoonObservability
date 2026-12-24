#!/usr/bin/env bash
# Bootstrap organization, projects, keys and scoped API tokens.
# Idempotent: safe to re-run; existing rows are reused, tokens are only
# created once (token values are printed — capture them into your secret
# store immediately; they cannot be retrieved later in plain text).
#
# Usage:
#   scripts/bootstrap-org.sh [admin-email]     # default admin@regemoon.local
#
# Requires: stack running, first admin created via scripts/bootstrap-admin.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

ADMIN_EMAIL="${1:-admin@regemoon.local}"

cat > /tmp/regemoon-bootstrap-org.py <<'EOF'
import json

from django.contrib.auth import get_user_model
from apps.organizations_ext.models import Organization, OrganizationUser
from apps.projects.models import Project, ProjectKey
from apps.api_tokens.models import APIToken

USER_EMAIL = "ADMIN_EMAIL_PLACEHOLDER"

user = get_user_model().objects.get(email=USER_EMAIL)

org, _ = Organization.objects.get_or_create(
    slug="regemoon", defaults={"name": "Regemoon"}
)
if not OrganizationUser.objects.filter(organization=org, user=user).exists():
    OrganizationUser.objects.create(organization=org, user=user, role=3)  # Owner

results = {}
for slug, name, platform in [
    ("aigate-android", "AIGate Android", "android"),
    ("ai-creative-platform-bridge", "AI Creative Platform Bridge", "python"),
    ("acceptance-tests", "Acceptance Tests", "other"),
]:
    proj, created = Project.objects.get_or_create(
        organization=org, slug=slug,
        defaults={"name": name, "platform": platform},
    )
    results[slug] = {"created": created, "id": proj.id}


def ensure_token(label, scopes):
    tok = APIToken.objects.filter(user=user, label=label).first()
    if tok is None:
        tok = APIToken.objects.create(user=user, label=label)
        tok.add_permissions(scopes)
        return {"label": label, "token": tok.token, "scopes": tok.get_scopes(), "note": "created now — store securely"}
    return {"label": label, "token": tok.token, "scopes": tok.get_scopes(), "note": "pre-existing"}


tokens = [
    ensure_token("ci-artifact-upload", ["project:releases", "project:write", "project:read"]),
    ensure_token("agent-readonly", ["project:read", "event:read", "org:read"]),
]

dsns = {}
for slug in results:
    proj = Project.objects.get(organization=org, slug=slug)
    pk = ProjectKey.objects.filter(project=proj).first()
    if pk is None:
        pk = ProjectKey.objects.create(project=proj)
    dsns[slug] = pk.get_dsn()

print("REGEMOON_BOOTSTRAP_JSON=" + json.dumps(
    {"projects": results, "tokens": tokens, "dsns": dsns}, indent=1))
EOF

sed -i "s/ADMIN_EMAIL_PLACEHOLDER/${ADMIN_EMAIL}/" /tmp/regemoon-bootstrap-org.py

docker compose cp /tmp/regemoon-bootstrap-org.py glitchtip:/tmp/regemoon-bootstrap-org.py >/dev/null
docker compose exec -T glitchtip python manage.py shell < /tmp/regemoon-bootstrap-org.py 2>&1 | grep -A100 REGEMOON_BOOTSTRAP_JSON
rm -f /tmp/regemoon-bootstrap-org.py

cat >&2 <<'MSG'

Next steps:
  1. Fix the DSN host: the DSNs above point at the container-internal port.
     If GlitchTip runs behind nginx on another host/port, update the project
     DSNs in the dashboard (Project Settings > Keys) or set GLITCHTIP_DOMAIN
     in .env and recreate keys.
  2. Store token values in your secret store NOW (they are shown once).
  3. Clients use only the public DSNs — never the API tokens.
MSG