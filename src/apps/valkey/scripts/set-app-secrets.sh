#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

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
    if [ "$APP" = "wordpress" ]; then
        echo "WORDPRESS_VALKEY_PASSWORD must be set in .env" >&2
        exit 1
    fi
    exit 0
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic "${APP}-valkey-credentials" --from-literal=host="valkey" --from-literal=port="6379" --from-literal=username="$username" --from-literal=password="$password" --from-literal=database="$database" --from-literal=prefix="$prefix" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added ${APP} Valkey credentials as a secret"
