#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

for var in OAUTH2_PROXY_CLIENT_SECRET OAUTH2_PROXY_COOKIE_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret OAUTH2_PROXY_CLIENT_SECRET || exit 1
refuse_template_secret OAUTH2_PROXY_COOKIE_SECRET || exit 1

case "${OAUTH2_PROXY_COOKIE_SECRET}" in
    *[!A-Za-z0-9_-]*)
        echo "OAUTH2_PROXY_COOKIE_SECRET must be base64url of 16, 24 or 32 bytes (no '+', '/' or '=')" >&2
        exit 1
        ;;
esac

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic oauth2-proxy-secrets --from-literal=client-secret="${OAUTH2_PROXY_CLIENT_SECRET}" --from-literal=cookie-secret="${OAUTH2_PROXY_COOKIE_SECRET}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added oauth2-proxy secrets"
