#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "KEYCLOAK REALM TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the keycloak realm template"

REALM="src/apps/keycloak/config/kosmos-realm.json"
RENDER="src/apps/keycloak/scripts/set-config.sh"

if [ ! -f "$REALM" ]; then
  fail "Missing realm template: $REALM"
fi

echo "      - checking the realm is the single kosmos identity domain"
if [ "$(jq -r '.realm' "$REALM")" != "kosmos" ]; then
  fail "the realm must be named kosmos"
fi
if [ "$(jq -r '.enabled' "$REALM")" != "true" ]; then
  fail "the realm must be enabled"
fi

echo "      - checking both platform groups exist"
for group in kosmos-admins kosmos-users; do
  if [ "$(jq -r --arg g "$group" '[.groups[] | select(.name == $g)] | length' "$REALM")" -ne 1 ]; then
    fail "the realm must declare the $group group exactly once"
  fi
done

echo "      - checking the admin user is a kosmos-admins member"
if [ "$(jq -r '.users | length' "$REALM")" -lt 1 ]; then
  fail "the realm must declare the admin user"
fi
if [ "$(jq -r '.users[0].groups | index("/kosmos-admins") // empty' "$REALM")" = "" ]; then
  fail "the admin user must be in /kosmos-admins"
fi

echo "      - checking the regular user is a kosmos-users member"
if [ "$(jq -r '.users[1].groups | index("/kosmos-users") // empty' "$REALM")" = "" ]; then
  fail "the regular user must be in /kosmos-users"
fi

echo "      - checking the forgejo client contract"
if [ "$(jq -r '.clients[0].clientId' "$REALM")" != "forgejo" ]; then
  fail "the realm must declare the forgejo client"
fi
if [ "$(jq -r '.clients[0].publicClient' "$REALM")" != "false" ]; then
  fail "the forgejo client must be confidential"
fi
# The callback path carries the OIDC source's name, which is the organisation's,
# so the client allows the whole path rather than one provider name.
if [ "$(jq -r '.clients[0].redirectUris | map(select(startswith("https://git.kosmos.local/user/oauth2/"))) | length' "$REALM")" -eq 0 ]; then
  fail "the forgejo redirect URI is missing"
fi
if [ "$(jq -r '[.clientScopes[]? | select(.name == "groups") | .protocolMappers[]? | select(.protocolMapper == "oidc-group-membership-mapper")] | length' "$REALM")" -ne 1 ]; then
  fail "the groups client scope must map group membership into its tokens"
fi
if [ "$(jq -r '.clients[0].attributes["pkce.code.challenge.method"]' "$REALM")" != "S256" ]; then
  fail "the forgejo client must require PKCE (S256)"
fi

echo "      - checking the groups client scope is declared and requested"
if [ "$(jq -r '[.clientScopes[]? | select(.name == "groups")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare a groups client scope"
fi
if [ "$(jq -r '[.clientScopes[] | select(.name == "groups") | .protocolMappers[] | select(.protocolMapper == "oidc-group-membership-mapper")] | length' "$REALM")" -ne 1 ]; then
  fail "the groups client scope must carry the group membership mapper"
fi
for required in profile email groups; do
  if [ "$(jq -r --arg n "$required" '[.clientScopes[]? | select(.name == $n)] | length' "$REALM")" -ne 1 ]; then
    fail "the realm must declare the $required client scope"
  fi
  if [ "$(jq -r --arg n "$required" '.clients[0].defaultClientScopes | index($n) // empty' "$REALM")" = "" ]; then
    fail "the forgejo client must include the $required scope by default"
  fi
done

echo "      - checking no secret is committed in the template"
if ! grep -Fq '__FORGEJO_OIDC_CLIENT_SECRET__' "$REALM"; then
  fail "the client secret must stay a placeholder in the committed template"
fi
if ! grep -Fq '__ADMIN_PASSWORD__' "$REALM"; then
  fail "the admin password must stay a placeholder in the committed template"
fi

echo "      - checking the render injects every placeholder"
for token in __ADMIN_USERNAME__ __ADMIN_EMAIL__ __ADMIN_PASSWORD__ __FORGEJO_OIDC_CLIENT_SECRET__ __SIGNUP_CLIENT_SECRET__; do
  if ! grep -Fq "$token" "$REALM"; then
    fail "the template is missing the $token placeholder"
  fi
done
for arg in admin_username admin_password admin_email forgejo_secret signup_secret; do
  if ! grep -Fq -- "--arg $arg" "$RENDER"; then
    fail "set-config.sh must pass --arg $arg to jq"
  fi
done

echo "      - checking the sign-up client can create an account"
if [ "$(jq -r '[.clients[] | select(.clientId == "signup")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare exactly one signup client"
fi
signup="$(jq -r '.clients[] | select(.clientId == "signup")' "$REALM")"
if [ "$(jq -r '.publicClient' <<<"$signup")" != "false" ]; then
  fail "the signup client must be confidential: it creates accounts"
fi
if [ "$(jq -r '.serviceAccountsEnabled' <<<"$signup")" != "true" ]; then
  fail "the signup client must have a service account"
fi
if [ "$(jq -r '.standardFlowEnabled' <<<"$signup")" != "false" ]; then
  fail "the signup client is never a browser's redirect target"
fi
if [ "$(jq -r '.secret' <<<"$signup")" != "__SIGNUP_CLIENT_SECRET__" ]; then
  fail "the signup client's secret must stay a placeholder in the committed template"
fi
if ! grep -Fq 'create clients -r kosmos' "src/apps/keycloak/scripts/bootstrap.sh"; then
  fail "an existing realm keeps its import, so apply must create the client"
fi
if ! grep -Fq 'signup_enabled' "src/apps/keycloak/scripts/set-config.sh"; then
  fail "sign-up must be published only where the deployment allows it"
fi
if ! grep -Fq 'service-account-signup' "src/apps/keycloak/scripts/bootstrap.sh"; then
  fail "the service account's roles must be reconciled on every apply"
fi
# By id, not by position: a client added ahead of it in the template would
# otherwise receive the secret, and the signup client keep the placeholder.
if ! grep -Fq 'select(.clientId == "signup") | .secret) = $signup_secret' "src/apps/keycloak/scripts/set-config.sh"; then
  fail "set-config.sh must render the secret onto the signup client by id"
fi
if ! grep -Fq 'for role in manage-users view-users query-groups; do' "src/apps/keycloak/scripts/bootstrap.sh"; then
  fail "the signup service account must be granted manage-users, view-users and query-groups"
fi
if ! grep -Fq -- '--rolename "$role"' "src/apps/keycloak/scripts/bootstrap.sh"; then
  fail "each role must be granted to service-account-signup"
fi

echo "    - keycloak realm template is valid"
