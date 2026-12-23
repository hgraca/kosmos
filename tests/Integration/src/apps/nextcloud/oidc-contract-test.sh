#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD OIDC TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the nextcloud sign-in wiring"

echo "      - checking the client the drive signs in with exists in the realm"
if [ "$(jq -r '[.clients[] | select(.clientId == "nextcloud")] | length' src/apps/keycloak/config/talos-cloud-realm.json)" -ne 1 ]; then
  fail "the realm must declare the nextcloud client"
fi

echo "      - checking the app provisions it for a realm that already exists"
grep -Fq 'provision-client.sh' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "the import only fires on a fresh realm; the client must be provisioned"
grep -Fq 'CLIENT_ID="${NEXTCLOUD_OIDC_CLIENT_ID:-nextcloud}"' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "the client id must be overridable and named in one place"

SEED="src/apps/nextcloud/scripts/seed.sh"
echo "      - checking the provider is configured from the platform's issuer"
grep -Fq 'user_oidc:provider talos-cloud' "$SEED" || fail "the provider must be registered on every apply"
grep -Fq 'DISCOVERY="${ISSUER%/}/.well-known/openid-configuration"' "$SEED" ||
  fail "the provider must discover from the realm's own issuer"
grep -Fq -- '--mapping-uid=preferred_username' "$SEED" ||
  fail "the realm's username is the address Talos Cloud issued"
grep -Fq -- '--group-provisioning=1' "$SEED" || fail "the realm's groups must reach the drive"
grep -Fq -- '--unique-uid=0' "$SEED" ||
  fail "a hashed uid would ignore the mapped value"

echo "      - checking Keycloak is the only door"
grep -Fq 'allow_multiple_user_backends --type=string --value=0' "$SEED" ||
  fail "the local password form must be switched off"
apps_loop="$(grep -E '^for app in .*"?\$THEME_APP"?.*; do$' "$SEED")" ||
  fail "the seed enables the apps it carries in one loop"
for app in user_oidc calendar contacts mail; do
  grep -qw -- "$app" <<<"$apps_loop" ||
    fail "$app must be enabled beside the theme"
done

echo "      - checking the backend is in the image, not fetched at run time"
docker_loop="$(grep -E '^[[:space:]]*for app in .*user_oidc-v[0-9]' src/apps/nextcloud/Dockerfile)" ||
  fail "the apps the release does not ship are unpacked from pinned releases"
for app in user_oidc calendar contacts eurooffice mail; do
  grep -Eq -- "${app}-v[0-9]+\.[0-9]+\.[0-9]+( |;)" <<<"$docker_loop" ||
    fail "$app must be baked in from an exact pinned release (${app}-vX.Y.Z)"
done
if grep -Fq 'apps.nextcloud.com' <<<"$docker_loop"; then
  fail "the image never installs from the app store"
fi
if grep -rEq 'app:install' src/apps/nextcloud; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "    - nextcloud sign-in wiring is valid"
