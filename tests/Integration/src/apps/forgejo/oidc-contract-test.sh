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
if ! grep -Fq 'openid email profile' "$bootstrap"; then
  fail "the openid, email and profile scopes must be requested"
fi
if grep -Fq 'groups' <<<"$(grep -- '--scopes' "$bootstrap")"; then
  fail "groups is not a Keycloak client scope; the client mapper carries the claim"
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
