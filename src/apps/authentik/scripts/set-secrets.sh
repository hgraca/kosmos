#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ -z "${AUTHENTIK_SECRET_KEY:-}" ]; then
    echo "AUTHENTIK_SECRET_KEY must be set in .env" >&2
    exit 1
fi

if [ -z "${AUTHENTIK_BOOTSTRAP_TOKEN:-}" ]; then
    echo "AUTHENTIK_BOOTSTRAP_TOKEN must be set in .env" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic authentik-secrets --from-literal=secret-key="${AUTHENTIK_SECRET_KEY}" --from-literal=bootstrap-token="${AUTHENTIK_BOOTSTRAP_TOKEN}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Authentik secrets"
