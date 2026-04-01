#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ -z "${GRAFANA_ADMIN_USER:-}" ]; then
    echo "GRAFANA_ADMIN_USER must be set in .env" >&2
    exit 1
fi

if [ -z "${GRAFANA_ADMIN_PASSWORD:-}" ]; then
    echo "GRAFANA_ADMIN_PASSWORD must be set in .env" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic grafana-admin-credentials --from-literal=username="${GRAFANA_ADMIN_USER}" --from-literal=password="${GRAFANA_ADMIN_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Grafana secrets"
