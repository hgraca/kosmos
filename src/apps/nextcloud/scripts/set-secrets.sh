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
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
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
# the same rule the apply loop and the other mail transports ask. Staging and
# prod submit through Inbuxa as the no-reply sender. An empty host is what makes
# the image's smtp.config.php write no transport at all, rather than one
# pointing at an inbox that is not there.
# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh
smtp_host=""
smtp_username=""
smtp_password=""
mail_derivation_key=""
if smtp4dev_available; then
    smtp_host="smtp4dev"
elif inbuxa_available; then
    smtp_host="mail.${PLATFORM_DOMAIN}"
    smtp_username="no-reply@${PLATFORM_DOMAIN}"
    smtp_password="${INBUXA_SMTP_PASSWORD:-}"
    if [ -z "${smtp_password}" ] || [[ "${smtp_password}" == CHANGE_ME* ]]; then
        echo "ERROR: INBUXA_SMTP_PASSWORD must be set in .env" >&2
        exit 1
    fi
fi
if smtp4dev_available || inbuxa_available; then
    mail_derivation_key="${INBUXA_MAIL_DERIVATION_KEY:-}"
    if [ -z "${mail_derivation_key}" ] || [[ "${mail_derivation_key}" == CHANGE_ME* ]]; then
        if [ "${TALOS_CLOUD_ENV}" = "local" ]; then
            mail_derivation_key="${PLATFORM_NAME:-talos-cloud}-local-mail-derivation"
        else
            echo "ERROR: INBUXA_MAIL_DERIVATION_KEY must be set in .env" >&2
            exit 1
        fi
    fi
fi

join_credential_values() {
    local out="" first=1 value
    for value in "$@"; do
        if [ "$first" -eq 1 ]; then out="$value"; first=0; else out="${out}"$'\n'"$value"; fi
    done
    printf '%s' "$out"
}
previous_mail=""
if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials >/dev/null 2>&1; then
    previous_mail="$(join_credential_values \
        "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials -o jsonpath='{.data.smtp-host}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
        "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials -o jsonpath='{.data.smtp-username}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
        "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials -o jsonpath='{.data.smtp-password}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
        "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials -o jsonpath='{.data.mail-derivation-key}' 2>/dev/null | base64 -d 2>/dev/null || true)")"
fi
now_mail="$(join_credential_values "${smtp_host}" "${smtp_username}" "${smtp_password}" "${mail_derivation_key}")"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic nextcloud-credentials \
    --from-literal=nextcloud-username="${NEXTCLOUD_ADMIN_USERNAME}" \
    --from-literal=nextcloud-password="${NEXTCLOUD_ADMIN_PASSWORD}" \
    --from-literal=smtp-host="${smtp_host}" \
    --from-literal=smtp-username="${smtp_username}" \
    --from-literal=smtp-password="${smtp_password}" \
    --from-literal=mail-derivation-key="${mail_derivation_key}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

# smtp.config.php is read at pod start: a changed transport or credential
# reaches the running instance only after a restart.
if [ "${previous_mail}" != "${now_mail}" ] &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/nextcloud >/dev/null
fi

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic nextcloud-db-credentials \
    --from-literal=host="postgresql:5432" \
    --from-literal=database="${NEXTCLOUD_POSTGRESQL_DATABASE}" \
    --from-literal=username="${NEXTCLOUD_POSTGRESQL_USERNAME}" \
    --from-literal=password="${NEXTCLOUD_POSTGRESQL_PASSWORD}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

echo "Added the Nextcloud credentials and database secrets"
