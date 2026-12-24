#!/usr/bin/env bash
# Brings a fresh instance up and puts the OIDC client it signs in with into the
# live realm. Idempotent: an installed instance is left alone.
#
# The image installs itself only when it can tell the instance is new — it
# compares the version file on the volume with the image's, and our volume
# carries that file from the first boot on. So the installation is explicit here,
# where the database and the admin account are known.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
# A workstation reaches the cluster through the checkout's kubeconfig; the
# in-cluster Job that runs this reaches it through its ServiceAccount.
KUBECTL=(kubectl)
if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi
CLIENT_ID="${NEXTCLOUD_OIDC_CLIENT_ID:-nextcloud}"
PROVISION="src/apps/keycloak/scripts/provision-client.sh"

fail() {
    echo "Nextcloud bootstrap: $*" >&2
    exit 1
}

# The instance installs its database connection from this value, so a template
# placeholder is refused here too, before the first call to the cluster.
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret NEXTCLOUD_POSTGRESQL_PASSWORD || exit 1

# The admin account comes from the Secret, not from `.env`: that file carries the
# template placeholder, and one rule — in set-secrets — decides what the password
# actually is. Reading the Secret means the instance, `make creds` and the
# break-glass login cannot disagree.
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials >/dev/null 2>&1 ||
    fail "nextcloud-credentials is missing; set-secrets must run first"
admin_username="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials \
    -o jsonpath='{.data.nextcloud-username}' | base64 -d)"
admin_password="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret nextcloud-credentials \
    -o jsonpath='{.data.nextcloud-password}' | base64 -d)"
[ -n "$admin_username" ] && [ -n "$admin_password" ] || fail "the admin credentials in the Secret are empty"

for var in NEXTCLOUD_POSTGRESQL_DATABASE NEXTCLOUD_POSTGRESQL_USERNAME NEXTCLOUD_POSTGRESQL_PASSWORD; do
    [ -n "${!var:-}" ] || fail "${var} must be set in .env"
done

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment nextcloud 600 || fail "nextcloud deployment did not appear"

# The entrypoint syncs and installs before starting Apache; waiting for the web
# server keeps the status query from racing the image's own first-boot install.
for _ in {1..180}; do
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -c nextcloud deployment/nextcloud -- \
        pgrep -x apache2 >/dev/null 2>&1 && break
    sleep 2
done
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -c nextcloud deployment/nextcloud -- \
    pgrep -x apache2 >/dev/null 2>&1 ||
    fail "the nextcloud web server did not start"

occ() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php /var/www/html/occ "$@"
}

# A status query that fails is not "not installed": guessing that way would run
# `maintenance:install` against a live instance on a transient CLI error.
status="$(occ status --output=json 2>/dev/null)" || fail "could not read the instance status"
installed="$(jq -r '.installed' <<<"${status}" 2>/dev/null)" || fail "the instance status is not JSON"
case "$installed" in
    true) echo "Nextcloud is installed" ;;
    false)
        echo "Installing Nextcloud"
        occ maintenance:install -n \
            --admin-user "$admin_username" \
            --admin-pass "$admin_password" \
            --data-dir /var/www/html/data \
            --database pgsql \
            --database-name "$NEXTCLOUD_POSTGRESQL_DATABASE" \
            --database-user "$NEXTCLOUD_POSTGRESQL_USERNAME" \
            --database-pass "$NEXTCLOUD_POSTGRESQL_PASSWORD" \
            --database-host postgresql:5432 >/dev/null ||
            fail "the instance could not be installed"
        echo "Installed Nextcloud"
        ;;
    *) fail "unexpected instance status: ${installed}" ;;
esac

# Confirm the deployment is ready after the install.
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/nextcloud --timeout=600s >/dev/null ||
    fail "nextcloud did not become ready"

# The realm import runs once, for a realm that does not exist yet, so the client
# this app signs in with has to be created against a realm that is already there.
[ -x "$PROVISION" ] || fail "${PROVISION} is missing"
"$PROVISION" "$CLIENT_ID"
