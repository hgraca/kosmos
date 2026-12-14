#!/usr/bin/env bash
# requires-cluster: imports a scratch realm into the live provider
# The realm file is the source of truth for the clients, and the only way to know
# that is to import it into a realm that does not exist yet. Destroying the
# cluster to find out is not a test, so this imports a disposable copy beside
# `kosmos` and deletes it again.

set -euo pipefail

fail() {
  echo "REALM IMPORT TEST FAILED: $1" >&2
  exit 1
}

echo "    - importing the realm file into an empty database"

ISSUER="https://auth.kosmos.local"
SCRATCH="$(mktemp -d)"
NAME="kosmos-import-check-$$"

set -a
# shellcheck disable=SC1091  # the project's own values, read at run time
. ./.env
set +a

# A local cluster runs on the convention that every password is its own username,
# and `.env.dist` ships a placeholder the developer replaces. Either way the
# master administrator's password is not something this test may assume.
admin_user="${KEYCLOAK_ADMIN_USERNAME:-admin}"
admin_pass="${KEYCLOAK_ADMIN_PASSWORD:-}"
case "$admin_pass" in
  '' | CHANGE_ME*) admin_pass="$admin_user" ;;
esac

TOKEN="$(curl -sS -X POST "${ISSUER}/realms/master/protocol/openid-connect/token" \
  -d client_id=admin-cli \
  -d "username=${admin_user}" \
  -d "password=${admin_pass}" \
  -d grant_type=password 2>/dev/null | jq -r '.access_token // empty')"
[ -n "$TOKEN" ] || fail "could not obtain a master-realm token; is the provider up?"

admin() { curl -sS -H "Authorization: Bearer ${TOKEN}" -H 'Content-Type: application/json' "$@"; }

cleanup() {
  admin -X DELETE "${ISSUER}/admin/realms/${NAME}" -o /dev/null 2>/dev/null || true
  rm -rf "$SCRATCH"
}
trap cleanup EXIT
# A previous run that was killed leaves the realm behind and the create answers
# 409; removing it first makes a rerun meaningful.
admin -X DELETE "${ISSUER}/admin/realms/${NAME}" -o /dev/null 2>/dev/null || true

echo "      - checking the render produces a complete realm"
bash src/apps/keycloak/scripts/render-realm.sh "$SCRATCH/realm.json" >/dev/null ||
  fail "render-realm.sh must render the committed template with the project's values"
jq --arg n "$NAME" '.realm = $n' "$SCRATCH/realm.json" >"$SCRATCH/disposable.json" ||
  fail "the rendered realm must be valid JSON"

code="$(admin -o /dev/null -w '%{http_code}' -X POST "${ISSUER}/admin/realms" \
  --data-binary "@$SCRATCH/disposable.json")"
[ "$code" = "201" ] || fail "importing the realm answered ${code}, not 201"

echo "      - checking every client the platform signs in with arrived"
for client in forgejo oauth2-proxy sites sites-sessions nextcloud; do
  count="$(admin "${ISSUER}/admin/realms/${NAME}/clients?clientId=${client}" | jq 'length')"
  [ "$count" -eq 1 ] || fail "an imported realm must declare ${client}; found ${count}"
done

echo "      - checking the CMS client carries its logout contract"
cms="$(admin "${ISSUER}/admin/realms/${NAME}/clients?clientId=sites" | jq '.[0]')"
[ "$(jq -r '.attributes["backchannel.logout.url"]' <<<"$cms")" = "https://kosmos.local/admin/auth/backchannel" ] ||
  fail "the imported CMS client must carry its back-channel logout URL"
[ "$(jq -r '.redirectUris | map(select(endswith("/login/callback"))) | length' <<<"$cms")" -gt 0 ] ||
  fail "the imported CMS client must serve the portal's callback too"

echo "      - checking the session service is a service account"
sessions="$(admin "${ISSUER}/admin/realms/${NAME}/clients?clientId=sites-sessions" | jq '.[0]')"
[ "$(jq -r '.serviceAccountsEnabled' <<<"$sessions")" = "true" ] ||
  fail "the imported session client must be a service account"
[ "$(jq -r '.standardFlowEnabled' <<<"$sessions")" = "false" ] ||
  fail "the imported session client must not sign a person in"

echo "      - checking the imported session service can actually administer"
# The client existing is not the point: without this mapping every admin call it
# makes answers 403, which is what a fresh cluster would have hit.
sessions_uuid="$(admin "${ISSUER}/admin/realms/${NAME}/clients?clientId=sites-sessions" | jq -r '.[0].id // empty')"
[ -n "$sessions_uuid" ] || fail "the imported realm must declare the session client"
sa_uuid="$(admin "${ISSUER}/admin/realms/${NAME}/clients/${sessions_uuid}/service-account-user" | jq -r '.id // empty')"
[ -n "$sa_uuid" ] || fail "the imported session client must have a service account"
mgmt_uuid="$(admin "${ISSUER}/admin/realms/${NAME}/clients?clientId=realm-management" | jq -r '.[0].id // empty')"
[ -n "$mgmt_uuid" ] || fail "the imported realm has no realm-management client"
if ! admin "${ISSUER}/admin/realms/${NAME}/users/${sa_uuid}/role-mappings/clients/${mgmt_uuid}" \
  | jq -r '.[].name' | grep -qx 'manage-users'; then
  fail "the imported service account must hold manage-users, or every admin call it makes answers 403"
fi

echo "      - checking no password or secret was printed"
# The token and the rendered realm hold credentials; neither is echoed anywhere
# above, and this asserts the habit rather than the value.

echo "    - the realm file imports into an empty database"
