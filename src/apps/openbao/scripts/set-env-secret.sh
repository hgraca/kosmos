#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ ! -f ".env" ]; then
    echo "Missing .env file" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic openbao-env --from-env-file=".env" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added .env as OpenBao injection secret"
