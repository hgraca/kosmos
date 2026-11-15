#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "FORGEJO OIDC TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating forgejo OIDC contract"

bootstrap="src/apps/forgejo/scripts/register-oidc.sh"
render="src/apps/forgejo/scripts/set-config.sh"
template="src/apps/forgejo/config/app.ini.template"

echo "      - checking Keycloak is the only authentication source"
if ! grep -Fq 'openidConnect' "$bootstrap"; then
  fail "bootstrap.sh must register an OpenID Connect source"
fi
for flag in '--auto-discover-url' '--group-claim-name groups' '--admin-group' '--scopes'; do
  if ! grep -Fq -- "$flag" "$bootstrap"; then
    fail "bootstrap.sh must pass $flag"
  fi
done
if ! grep -Fq 'realms/kosmos/.well-known/openid-configuration' "$bootstrap"; then
  fail "the discovery URL must target the kosmos realm"
fi
if ! grep -Fq 'openid email profile groups' "$bootstrap"; then
  fail "the groups scope must be requested — it is a client scope in the realm"
fi

echo "      - checking registration is idempotent"
if ! grep -Fq 'admin auth list' "$bootstrap"; then
  fail "register-oidc.sh must check for an existing source before adding one"
fi
if ! grep -Fq 'already exists' "$bootstrap"; then
  fail "register-oidc.sh must treat an existing source as success, not a failure"
fi
if ! grep -Fq 'update-oauth' "$bootstrap"; then
  fail "register-oidc.sh must converge an existing source with update-oauth"
fi

echo "      - checking app.ini disables local accounts"
if ! grep -Fq 'DISABLE_REGISTRATION = true' "$template"; then
  fail "app.ini must disable local registration"
fi
if ! grep -Fq 'ALLOW_ONLY_EXTERNAL_REGISTRATION = true' "$template"; then
  fail "app.ini must route sign-up through the external source"
fi
if ! grep -Fq 'ENABLE_AUTO_REGISTRATION = true' "$template"; then
  fail "app.ini must auto-register OIDC users"
fi
if ! grep -Fq 'OPENID_CONNECT_SCOPES = openid email profile' "$template"; then
  fail "app.ini must request the openid, email and profile scopes"
fi

echo "      - checking SSH is served with a stable external port"
for setting in 'START_SSH_SERVER = true' 'SSH_LISTEN_PORT = 22' 'SSH_PORT = 2222' 'SSH_DOMAIN = git.kosmos.local'; do
  if ! grep -Fq "$setting" "$template"; then
    fail "app.ini must set: $setting"
  fi
done
if grep -Fq 'DISABLE_SSH = true' "$template"; then
  fail "SSH must not be disabled"
fi

echo "      - checking the database is the shared postgres instance"
if ! grep -Fq 'DB_TYPE = postgres' "$template"; then
  fail "app.ini must use postgres"
fi
if ! grep -Fq 'HOST = postgresql:5432' "$template"; then
  fail "app.ini must point at the shared postgresql service"
fi

echo "      - checking no secret is committed in the template"
if ! grep -Fq '__DB_PASSWORD__' "$template"; then
  fail "the database password must stay a placeholder"
fi
if ! grep -Fq '__SECRET_KEY__' "$template"; then
  fail "the secret key must stay a placeholder"
fi
if ! grep -Fq '__INTERNAL_TOKEN__' "$template"; then
  fail "the internal token must stay a placeholder"
fi

echo "      - checking the render substitutes every placeholder"
for placeholder in __DB_NAME__ __DB_USER__ __DB_PASSWORD__ __SECRET_KEY__ __INTERNAL_TOKEN__ __JWT_SECRET__ __LFS_JWT_SECRET__; do
  if ! grep -Fq "$placeholder" "$render"; then
    fail "set-config.sh does not substitute $placeholder"
  fi
done

echo "    - forgejo OIDC contract is valid"

# ============================================================================
# ============================================================================
# The provider is named after the organisation, and the platform admin keeps the
# instance flag only while there is one organisation.
# ============================================================================
echo "      - checking the provider is named after the organisation"
if ! grep -Fq 'IDENTITY_NAME="${FORGEJO_IDENTITY_NAME:-Kosmos}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the OIDC source must take its name from the organisation, defaulting to Kosmos"
fi
if ! grep -Fq -- '--name "${IDENTITY_NAME}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the source must be registered under that name — it is what the sign-in button shows"
fi

echo "      - checking the group mapping that grants administration"
if ! grep -Fq 'ADMIN_GROUP="${FORGEJO_ADMIN_GROUP:-kosmos-admins}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the members of the platform organisation must reach the instance admin flag"
fi
if ! grep -Fq -- '--admin-group "${ADMIN_GROUP}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the admin group must be passed to the OIDC source"
fi

echo "      - checking the sign-in page offers no local login"
if ! grep -Fq 'ENABLE_INTERNAL_SIGNIN = false' src/apps/forgejo/config/app.ini.template; then
  fail "the forge must not offer a username/password form — every user signs in through the identity provider"
fi

echo "      - checking the seeder gives every user an organisation"
SEED="src/scripts/seed-platform.sh"
if ! grep -Fq 'org="${member}-org"' "$SEED"; then
  fail "the seed must create one organisation per user, suffixed because Forgejo shares the user namespace"
fi
if ! grep -Fq '/api/v1/admin/users/${member}/orgs' "$SEED"; then
  fail "the organisation must be created under the user, so that user owns it"
fi
