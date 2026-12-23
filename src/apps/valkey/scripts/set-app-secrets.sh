#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

if [ -z "${APP:-}" ]; then
    echo "APP is required" >&2
    exit 1
fi

app_upper="${APP^^}"
app_upper="${app_upper//-/_}"
username_var="${app_upper}_VALKEY_USERNAME"
password_var="${app_upper}_VALKEY_PASSWORD"
database_var="${app_upper}_VALKEY_DATABASE"
prefix_var="${app_upper}_VALKEY_PREFIX"

username="${!username_var:-$APP}"
password="${!password_var:-}"
database="${!database_var:-0}"
prefix="${!prefix_var:-$APP:}"

if [ -z "$password" ]; then
    exit 0
fi

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret "$password_var" || exit 1

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic "${APP}-valkey-credentials" --from-literal=host="valkey" --from-literal=port="6379" --from-literal=username="$username" --from-literal=password="$password" --from-literal=database="$database" --from-literal=prefix="$prefix" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added ${APP} Valkey credentials as a secret"

# The credentials are only half of it: `users.acl` is what admits this consumer's
# username and key patterns, and only `set-secrets.sh` regenerates it. Without
# this an `apply APP=<consumer>` — the documented single-app path — hands the app
# a password the server answers NOPERM to.
acl_script="src/apps/valkey/scripts/set-secrets.sh"
if [ -x "$acl_script" ] && [ -n "${VALKEY_ADMIN_PASSWORD:-}" ]; then
    TALOS_CLOUD_NAMESPACE="$TALOS_CLOUD_NAMESPACE" "$acl_script" >/dev/null
fi
