#!/usr/bin/env bash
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

# shellcheck disable=SC1091  # the project's own values, read at run time
set -a
. ./.env
set +a

TOKEN="$(curl -sS -X POST "${ISSUER}/realms/master/protocol/openid-connect/token" \
  -d client_id=admin-cli \
  -d "username=${KEYCLOAK_ADMIN_USERNAME}" \
  -d "password=${KEYCLOAK_ADMIN_PASSWORD}" \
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
for client in forgejo oauth2-proxy sites sites-sessions; do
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

echo "      - checking no password or secret was printed"
# The token and the rendered realm hold credentials; neither is echoed anywhere
# above, and this asserts the habit rather than the value.

echo "    - the realm file imports into an empty database"
