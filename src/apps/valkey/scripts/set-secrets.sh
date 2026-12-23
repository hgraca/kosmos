#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

if [ -z "${VALKEY_ADMIN_PASSWORD:-}" ]; then
    echo "VALKEY_ADMIN_PASSWORD must be set in .env" >&2
    exit 1
fi

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret VALKEY_ADMIN_PASSWORD || exit 1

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
    refuse_template_secret "$password_var" || exit 1
    # A consumer that also keeps something here under a key prefix it cannot
    # choose — phpredis writes sessions as PHPREDIS_SESSION:<id> — names the
    # extra patterns in <APP>_VALKEY_KEY_PATTERNS, space separated.
    patterns="~${prefix}*"
    patterns_var="${app_upper}_VALKEY_KEY_PATTERNS"
    for pattern in ${!patterns_var:-}; do
        patterns+=" ~${pattern}"
    done
    # Not `+@all`: the key prefix bounds what a client can *find*, not what it
    # can *do* — FLUSHALL and CONFIG touch no key at all. An app gets every
    # command except the administrative and dangerous families, plus the three
    # keyless ones that would take the whole cache down, spelled out so the
    # intent survives a category reshuffle.
    acl_content+="user $username on >$password $patterns &* +@all -@admin -@dangerous -flushall -flushdb -swapdb"$'\n'
done

# The server reads the ACL file at startup, so a changed one only takes effect
# on a restart. Comparing first keeps an apply that changed nothing from
# restarting the cache under every consumer.
previous_acl="$(kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" get secret valkey-acl \
    -o go-template='{{index .data "users.acl"}}' 2>/dev/null | base64 -d 2>/dev/null || true)"

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic valkey-acl --from-literal=users.acl="$acl_content" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic valkey-admin-credentials --from-literal=username="admin" --from-literal=password="${VALKEY_ADMIN_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
if [ "$previous_acl" != "${acl_content%$'\n'}" ]; then
    # A changed ACL only takes effect on a restart, and a restart that does not
    # land leaves every consumer on the old rules — a failure the apply has to
    # see, or a rotated credential silently stops working.
    if kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" get deployment/valkey >/dev/null 2>&1; then
        kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/valkey >/dev/null ||
            { echo "ERROR: could not restart valkey to load the new ACL" >&2; exit 1; }
        kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/valkey --timeout=180s >/dev/null ||
            { echo "ERROR: valkey did not come back with the new ACL" >&2; exit 1; }
    else
        echo "WARN: the ACL changed; valkey is not deployed yet, so nothing reloads it" >&2
    fi
fi

echo "Added Valkey ACL and admin credentials as secrets"
