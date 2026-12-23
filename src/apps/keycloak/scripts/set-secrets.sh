#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

for var in KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_PASSWORD KEYCLOAK_ADMIN_EMAIL \
    KEYCLOAK_POSTGRESQL_USERNAME KEYCLOAK_POSTGRESQL_PASSWORD; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

case "${KEYCLOAK_ADMIN_PASSWORD}" in
    CHANGE_ME*)
        echo "KEYCLOAK_ADMIN_PASSWORD still holds its template value; set a real one in .env" >&2
        exit 1
        ;;
esac

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret KEYCLOAK_POSTGRESQL_PASSWORD || exit 1

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic keycloak-db-credentials --from-literal=username="${KEYCLOAK_POSTGRESQL_USERNAME}" --from-literal=password="${KEYCLOAK_POSTGRESQL_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic keycloak-bootstrap-credentials --from-literal=username="${KEYCLOAK_ADMIN_USERNAME}" --from-literal=password="${KEYCLOAK_ADMIN_PASSWORD}" --from-literal=email="${KEYCLOAK_ADMIN_EMAIL}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Keycloak secrets"
