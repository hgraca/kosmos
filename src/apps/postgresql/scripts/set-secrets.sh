#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

if [ -z "${POSTGRESQL_PASSWORD:-}" ]; then
    echo "POSTGRESQL_PASSWORD must be set in .env" >&2
    exit 1
fi

case "${POSTGRESQL_PASSWORD}" in
    CHANGE_ME*)
        echo "POSTGRESQL_PASSWORD still holds its template value; set a real one in .env" >&2
        exit 1
        ;;
esac

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic postgresql-credentials --from-literal=user="postgres" --from-literal=password="${POSTGRESQL_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added PostgreSQL secrets"
