#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ -z "${VALKEY_ADMIN_PASSWORD:-}" ]; then
    echo "VALKEY_ADMIN_PASSWORD must be set in .env" >&2
    exit 1
fi

acl_content=$'user default off
'
acl_content+="user admin on >${VALKEY_ADMIN_PASSWORD} ~* &* +@all"$'
'

for app_k8s_dir in src/apps/*/k8s; do
    [ -d "$app_k8s_dir" ] || continue
    app="${app_k8s_dir#src/apps/}"
    app="${app%/k8s}"
    if [ "$app" = "_template" ] || [ "$app" = "valkey" ]; then
        continue
    fi
    app_upper="${app^^}"
    app_upper="${app_upper//-/_}"
    username_var="${app_upper}_VALKEY_USERNAME"
    password_var="${app_upper}_VALKEY_PASSWORD"
    prefix_var="${app_upper}_VALKEY_PREFIX"
    username="${!username_var:-$app}"
    password="${!password_var:-}"
    prefix="${!prefix_var:-$app:}"
    if [ -z "$password" ]; then
        continue
    fi
    acl_content+="user $username on >$password ~$prefix* &* +@all"$'\n'
done

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic valkey-acl --from-literal=users.acl="$acl_content" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic valkey-admin-credentials --from-literal=username="admin" --from-literal=password="${VALKEY_ADMIN_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Valkey ACL and admin credentials as secrets"
