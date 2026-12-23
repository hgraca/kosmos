#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

for var in FORGEJO_POSTGRESQL_USERNAME FORGEJO_POSTGRESQL_PASSWORD FORGEJO_SECRET_KEY FORGEJO_INTERNAL_TOKEN; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

case "${FORGEJO_SECRET_KEY}" in
    CHANGE_ME*)
        echo "FORGEJO_SECRET_KEY still holds its template value; generate one in .env" >&2
        exit 1
        ;;
esac

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret FORGEJO_POSTGRESQL_PASSWORD || exit 1

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic forgejo-db-credentials --from-literal=username="${FORGEJO_POSTGRESQL_USERNAME}" --from-literal=password="${FORGEJO_POSTGRESQL_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Forgejo secrets"
