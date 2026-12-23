#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

if [ -z "${GARAGE_ADMIN_TOKEN:-}" ]; then
    echo "GARAGE_ADMIN_TOKEN must be set in .env" >&2
    exit 1
fi

if [ -z "${GARAGE_METRICS_TOKEN:-}" ]; then
    echo "GARAGE_METRICS_TOKEN must be set in .env" >&2
    exit 1
fi

if [ -z "${GARAGE_RPC_SECRET:-}" ]; then
    echo "GARAGE_RPC_SECRET must be set in .env" >&2
    exit 1
fi

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret GARAGE_ADMIN_TOKEN || exit 1
refuse_template_secret GARAGE_METRICS_TOKEN || exit 1
refuse_template_secret GARAGE_RPC_SECRET || exit 1

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic garage-credentials --from-literal=admin-token="${GARAGE_ADMIN_TOKEN}" --from-literal=metrics-token="${GARAGE_METRICS_TOKEN}" --from-literal=rpc-secret="${GARAGE_RPC_SECRET}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Garage secrets"
