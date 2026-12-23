#!/usr/bin/env bash
# The credentials the seed reads, handed to the CronJob as environment. They are
# the same values `make seed` uses on the workstation.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-${PLATFORM_NAME:-kosmos}}"
KOSMOS_ENV="${KOSMOS_ENV:-local}"

for var in KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_PASSWORD \
    KEYCLOAK_REALM_ADMIN_USERNAME \
    KOSMOS_ISSUER \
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

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic seeder-env \
    --from-literal=KOSMOS_ENV="${KOSMOS_ENV}" \
    --from-literal=FORGEJO_URL="${FORGEJO_URL:-https://git.kosmos.local}" \
    --from-literal=KOSMOS_ISSUER="${KOSMOS_ISSUER}" \
    --from-literal=KOSMOS_CORE_POSTGRESQL_DATABASE="${KOSMOS_CORE_POSTGRESQL_DATABASE:-kosmos-core}" \
    --from-literal=KEYCLOAK_POSTGRESQL_DATABASE="${KEYCLOAK_POSTGRESQL_DATABASE:-keycloak}" \
    --from-literal=KEYCLOAK_ADMIN_USERNAME="${KEYCLOAK_ADMIN_USERNAME}" \
    --from-literal=KEYCLOAK_ADMIN_PASSWORD="${KEYCLOAK_ADMIN_PASSWORD}" \
    --from-literal=KEYCLOAK_REALM_ADMIN_USERNAME="${KEYCLOAK_REALM_ADMIN_USERNAME}" \
    --from-literal=OAUTH2_PROXY_CLIENT_SECRET="${OAUTH2_PROXY_CLIENT_SECRET}" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added the seeder credentials"
