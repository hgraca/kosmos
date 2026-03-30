#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ -z "${WORDPRESS_DB_NAME:-}" ] || [ -z "${WORDPRESS_DB_USER:-}" ] || [ -z "${WORDPRESS_DB_PASSWORD:-}" ]; then
    echo "WORDPRESS_DB_NAME, WORDPRESS_DB_USER and WORDPRESS_DB_PASSWORD must be set in .env" >&2
    exit 1
fi
if [ -z "${WORDPRESS_ADMIN_USER:-}" ] || [ -z "${WORDPRESS_ADMIN_PASSWORD:-}" ] || [ -z "${WORDPRESS_ADMIN_EMAIL:-}" ]; then
    echo "WORDPRESS_ADMIN_USER, WORDPRESS_ADMIN_PASSWORD and WORDPRESS_ADMIN_EMAIL must be set in .env" >&2
    exit 1
fi
if [[ "${WORDPRESS_ADMIN_EMAIL}" != *@*.* ]]; then
    echo "WORDPRESS_ADMIN_EMAIL must be a valid email address" >&2
    exit 1
fi
if [ -z "${WORDPRESS_OIDC_ISSUER:-}" ] || [ -z "${WORDPRESS_OIDC_CLIENT_ID:-}" ] || [ -z "${WORDPRESS_OIDC_CLIENT_SECRET:-}" ]; then
    echo "WORDPRESS_OIDC_ISSUER, WORDPRESS_OIDC_CLIENT_ID and WORDPRESS_OIDC_CLIENT_SECRET must be set in .env for OIDC SSO" >&2
    exit 1
fi
if [ -z "${AUTHENTIK_BOOTSTRAP_TOKEN:-}" ]; then
    echo "AUTHENTIK_BOOTSTRAP_TOKEN must be set in .env so WordPress can call the Authentik REST API" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic wordpress-db-credentials --from-literal=database="${WORDPRESS_DB_NAME}" --from-literal=username="${WORDPRESS_DB_USER}" --from-literal=password="${WORDPRESS_DB_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added WordPress DB credentials as a secret"

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic wordpress-oidc-credentials --from-literal=issuer="${WORDPRESS_OIDC_ISSUER}" --from-literal=clientId="${WORDPRESS_OIDC_CLIENT_ID}" --from-literal=clientSecret="${WORDPRESS_OIDC_CLIENT_SECRET}" --from-literal=redirectUrl="${WORDPRESS_OIDC_REDIRECT_URL:-}" --from-literal=authentikApiToken="${AUTHENTIK_BOOTSTRAP_TOKEN}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added WordPress OIDC credentials as a secret"
