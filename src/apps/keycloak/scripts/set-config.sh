#!/usr/bin/env bash
# Renders the realm template with the real secrets and applies it as a
# ConfigMap. The template is committed; the rendered JSON never is.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
TEMPLATE="src/apps/keycloak/config/kosmos-realm.json"

for var in KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_PASSWORD KEYCLOAK_ADMIN_EMAIL \
    KEYCLOAK_REALM_ADMIN_USERNAME KEYCLOAK_REALM_ADMIN_EMAIL KEYCLOAK_REALM_ADMIN_PASSWORD \
    KEYCLOAK_USER_USERNAME KEYCLOAK_USER_PASSWORD KEYCLOAK_USER_EMAIL \
    KEYCLOAK_USER2_USERNAME KEYCLOAK_USER2_PASSWORD KEYCLOAK_USER2_EMAIL \
    FORGEJO_OIDC_CLIENT_SECRET OAUTH2_PROXY_CLIENT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

if [ ! -f "$TEMPLATE" ]; then
    echo "Missing realm template: $TEMPLATE" >&2
    exit 1
fi

# Development runs on guessable credentials: every declared user's password is
# its own username, so nothing in the environment has to be looked up. Any other
# environment takes the secrets from .env.
KOSMOS_ENV="${KOSMOS_ENV:-dev}"
if [ "$KOSMOS_ENV" = "dev" ]; then
    realm_admin_password="$KEYCLOAK_REALM_ADMIN_USERNAME"
    user_password="$KEYCLOAK_USER_USERNAME"
    user2_password="$KEYCLOAK_USER2_USERNAME"
else
    realm_admin_password="$KEYCLOAK_REALM_ADMIN_PASSWORD"
    user_password="$KEYCLOAK_USER_PASSWORD"
    user2_password="$KEYCLOAK_USER2_PASSWORD"
fi

rendered="$(mktemp "${TMPDIR:-/tmp}/kosmos-realm.XXXXXX.json")"
trap 'rm -f "$rendered"' EXIT

jq \
    --arg admin_username "${KEYCLOAK_REALM_ADMIN_USERNAME:-$KEYCLOAK_ADMIN_USERNAME}" \
    --arg admin_password "$realm_admin_password" \
    --arg admin_email "$KEYCLOAK_REALM_ADMIN_EMAIL" \
    --arg user_username "$KEYCLOAK_USER_USERNAME" \
    --arg user_password "$user_password" \
    --arg user_email "$KEYCLOAK_USER_EMAIL" \
    --arg user2_username "$KEYCLOAK_USER2_USERNAME" \
    --arg user2_password "$user2_password" \
    --arg user2_email "$KEYCLOAK_USER2_EMAIL" \
    --arg forgejo_secret "$FORGEJO_OIDC_CLIENT_SECRET" \
    --arg oauth2_secret "$OAUTH2_PROXY_CLIENT_SECRET" \
    '.users[0].username = $admin_username
     | .users[0].credentials[0].value = $admin_password
     | .users[0].email = $admin_email
     | .users[1].username = $user_username
     | .users[1].credentials[0].value = $user_password
     | .users[1].email = $user_email
     | .users[2].username = $user2_username
     | .users[2].credentials[0].value = $user2_password
     | .users[2].email = $user2_email
     | .clients[0].secret = $forgejo_secret
     | .clients[1].secret = $oauth2_secret' "$TEMPLATE" > "$rendered" || {
    echo "Could not render ${TEMPLATE} with jq" >&2
    exit 1
}

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create configmap keycloak-realm --from-file=kosmos-realm.json="$rendered" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Keycloak realm config"
