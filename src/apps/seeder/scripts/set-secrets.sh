#!/usr/bin/env bash
# The credentials the seed reads, handed to the CronJob as environment. They are
# the same values `make seed` uses on the workstation.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"

for var in KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_PASSWORD \
    KEYCLOAK_REALM_ADMIN_USERNAME \
    TALOS_CLOUD_ISSUER \
    OAUTH2_PROXY_CLIENT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret KEYCLOAK_ADMIN_PASSWORD || exit 1
refuse_template_secret OAUTH2_PROXY_CLIENT_SECRET || exit 1

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic seeder-env \
    --from-literal=TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV}" \
    --from-literal=FORGEJO_URL="${FORGEJO_URL:-https://git.${PLATFORM_DOMAIN}}" \
    --from-literal=TALOS_CLOUD_ISSUER="${TALOS_CLOUD_ISSUER}" \
    --from-literal=TALOS_CLOUD_CORE_POSTGRESQL_DATABASE="${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}" \
    --from-literal=KEYCLOAK_POSTGRESQL_DATABASE="${KEYCLOAK_POSTGRESQL_DATABASE:-keycloak}" \
    --from-literal=KEYCLOAK_ADMIN_USERNAME="${KEYCLOAK_ADMIN_USERNAME}" \
    --from-literal=KEYCLOAK_ADMIN_PASSWORD="${KEYCLOAK_ADMIN_PASSWORD}" \
    --from-literal=KEYCLOAK_REALM_ADMIN_USERNAME="${KEYCLOAK_REALM_ADMIN_USERNAME}" \
    --from-literal=OAUTH2_PROXY_CLIENT_SECRET="${OAUTH2_PROXY_CLIENT_SECRET}" \
    --from-literal=INBUXA_URL="${INBUXA_URL:-}" \
    --from-literal=INBUXA_ADMIN_PASSWORD="${INBUXA_ADMIN_PASSWORD:-}" \
    --from-literal=INBUXA_MAIL_DERIVATION_KEY="${INBUXA_MAIL_DERIVATION_KEY:-}" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added the seeder credentials"
