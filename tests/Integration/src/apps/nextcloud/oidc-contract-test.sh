#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD OIDC TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the nextcloud sign-in wiring"

echo "      - checking the client the drive signs in with exists in the realm"
if [ "$(jq -r '[.clients[] | select(.clientId == "nextcloud")] | length' src/apps/keycloak/config/kosmos-realm.json)" -ne 1 ]; then
  fail "the realm must declare the nextcloud client"
fi

echo "      - checking the app provisions it for a realm that already exists"
grep -Fq 'provision-client.sh' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "the import only fires on a fresh realm; the client must be provisioned"
grep -Fq 'CLIENT_ID="${NEXTCLOUD_OIDC_CLIENT_ID:-nextcloud}"' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "the client id must be overridable and named in one place"

SEED="src/apps/nextcloud/scripts/seed.sh"
echo "      - checking the provider is configured from the platform's issuer"
grep -Fq 'user_oidc:provider kosmos' "$SEED" || fail "the provider must be registered on every apply"
grep -Fq 'DISCOVERY="${ISSUER%/}/.well-known/openid-configuration"' "$SEED" ||
  fail "the provider must discover from the realm's own issuer"
grep -Fq -- '--mapping-uid=preferred_username' "$SEED" ||
  fail "the realm's username is the address Kosmos issued"
grep -Fq -- '--group-provisioning=1' "$SEED" || fail "the realm's groups must reach the drive"
grep -Fq -- '--unique-uid=0' "$SEED" ||
  fail "a hashed uid would ignore the mapped value"

echo "      - checking Keycloak is the only door"
grep -Fq 'allow_multiple_user_backends --type=string --value=0' "$SEED" ||
  fail "the local password form must be switched off"
grep -Fq 'for app in user_oidc calendar contacts "$THEME_APP"' "$SEED" ||
  fail "the OIDC backend, the groupware and the theme must all be enabled"

echo "      - checking the backend is in the image, not fetched at run time"
grep -Fq 'for app in user_oidc-v8.13.0 calendar-v6.6.7 contacts-v8.10.1; do' src/apps/nextcloud/Dockerfile ||
  fail "user_oidc, calendar and contacts must be baked in from pinned releases"
if grep -rEq 'app:install' src/apps/nextcloud; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "    - nextcloud sign-in wiring is valid"
