#!/usr/bin/env bash
# Renders the realm template with the real secrets and applies it as a
# ConfigMap. The template is committed; the rendered JSON never is.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
TEMPLATE="src/apps/keycloak/config/kosmos-realm.json"

for var in KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_PASSWORD KEYCLOAK_ADMIN_EMAIL \
    FORGEJO_OIDC_CLIENT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

if [ ! -f "$TEMPLATE" ]; then
    echo "Missing realm template: $TEMPLATE" >&2
    exit 1
fi

rendered="$(mktemp "${TMPDIR:-/tmp}/kosmos-realm.XXXXXX.json")"
trap 'rm -f "$rendered"' EXIT

jq \
    --arg admin_username "$KEYCLOAK_ADMIN_USERNAME" \
    --arg admin_password "$KEYCLOAK_ADMIN_PASSWORD" \
    --arg admin_email "$KEYCLOAK_ADMIN_EMAIL" \
    --arg forgejo_secret "$FORGEJO_OIDC_CLIENT_SECRET" \
    '.users[0].username = $admin_username
     | .users[0].credentials[0].value = $admin_password
     | .users[0].email = $admin_email
     | .clients[0].secret = $forgejo_secret' "$TEMPLATE" > "$rendered" || {
    echo "Could not render ${TEMPLATE} with jq" >&2
    exit 1
}

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create configmap keycloak-realm --from-file=kosmos-realm.json="$rendered" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Keycloak realm config"
