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

if [ -z "${AUTHENTIK_BOOTSTRAP_EMAIL:-}" ]; then
    echo "AUTHENTIK_BOOTSTRAP_EMAIL must be set in .env" >&2
    exit 1
fi

if [ -z "${AUTHENTIK_BOOTSTRAP_PASSWORD:-}" ]; then
    echo "AUTHENTIK_BOOTSTRAP_PASSWORD must be set in .env" >&2
    exit 1
fi

if [ -z "${AUTHENTIK_POSTGRESQL_DATABASE:-}" ] || [ -z "${AUTHENTIK_POSTGRESQL_USERNAME:-}" ] || [ -z "${AUTHENTIK_POSTGRESQL_PASSWORD:-}" ]; then
    echo "AUTHENTIK_POSTGRESQL_DATABASE, AUTHENTIK_POSTGRESQL_USERNAME and AUTHENTIK_POSTGRESQL_PASSWORD must be set in .env" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic authentik-secrets --from-literal=secret-key="${AUTHENTIK_SECRET_KEY}" --from-literal=bootstrap-token="${AUTHENTIK_BOOTSTRAP_TOKEN}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic authentik-postgresql-credentials --from-literal=database="${AUTHENTIK_POSTGRESQL_DATABASE}" --from-literal=username="${AUTHENTIK_POSTGRESQL_USERNAME}" --from-literal=password="${AUTHENTIK_POSTGRESQL_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic authentik-bootstrap-credentials --from-literal=email="${AUTHENTIK_BOOTSTRAP_EMAIL}" --from-literal=password="${AUTHENTIK_BOOTSTRAP_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Authentik secrets"
