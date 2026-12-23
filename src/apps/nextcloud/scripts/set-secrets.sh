#!/usr/bin/env bash
# The secrets Nextcloud reads: its own admin account, the shared database's
# credentials, and the mail transport when one runs in this environment.
#
# The cache and session credentials are not written here: they come from the
# valkey app's own per-consumer script, which writes
# `nextcloud-valkey-credentials` for every app that sets
# `NEXTCLOUD_VALKEY_PASSWORD`.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

# NEXTCLOUD_VALKEY_PASSWORD is here because the chart reads its cache Secret and
# the valkey app only writes it for a consumer that has a password: without it
# the pod starts into CreateContainerConfigError instead of failing the apply.
for var in NEXTCLOUD_ADMIN_USERNAME NEXTCLOUD_ADMIN_PASSWORD \
    NEXTCLOUD_POSTGRESQL_DATABASE NEXTCLOUD_POSTGRESQL_USERNAME NEXTCLOUD_POSTGRESQL_PASSWORD \
    NEXTCLOUD_VALKEY_PASSWORD; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# A template value is not a password. Development keeps the platform's rule —
# every password is its own username — and a shared instance refuses the
# placeholder rather than publishing the break-glass admin's password.
case "${NEXTCLOUD_ADMIN_PASSWORD}" in
    CHANGE_ME_*)
        if [ "$TALOS_CLOUD_ENV" = "local" ]; then
            NEXTCLOUD_ADMIN_PASSWORD="${NEXTCLOUD_ADMIN_USERNAME}"
        else
            echo "ERROR: NEXTCLOUD_ADMIN_PASSWORD still holds the template value" >&2
            exit 1
        fi
        ;;
esac

# The two consumer credentials this app depends on: it writes the database
# password, and requires the cache password its valkey hook writes the Secret
# from. Neither may still be the template's placeholder outside local.
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret NEXTCLOUD_POSTGRESQL_PASSWORD || exit 1
refuse_template_secret NEXTCLOUD_VALKEY_PASSWORD || exit 1

# smtp4dev is a development inbox, and one rule decides whether it runs here —
# the same rule the apply loop and the other mail transports ask. An empty host
# is what makes the image's smtp.config.php write no transport at all, rather
# than one pointing at an inbox that is not there.
# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh
smtp_host=""
if smtp4dev_available; then
    smtp_host="smtp4dev"
fi

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic nextcloud-credentials \
    --from-literal=nextcloud-username="${NEXTCLOUD_ADMIN_USERNAME}" \
    --from-literal=nextcloud-password="${NEXTCLOUD_ADMIN_PASSWORD}" \
    --from-literal=smtp-host="${smtp_host}" \
    --from-literal=smtp-username="" \
    --from-literal=smtp-password="" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic nextcloud-db-credentials \
    --from-literal=host="postgresql:5432" \
    --from-literal=database="${NEXTCLOUD_POSTGRESQL_DATABASE}" \
    --from-literal=username="${NEXTCLOUD_POSTGRESQL_USERNAME}" \
    --from-literal=password="${NEXTCLOUD_POSTGRESQL_PASSWORD}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

echo "Added the Nextcloud credentials and database secrets"
