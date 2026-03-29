#!/usr/bin/env bash

set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

printf "\n==> Resetting all credentials\n"

# ─── Step 1: Re-create all K8s secrets from .env ────────────────────────────

printf "\n--- Step 1: Re-creating all K8s secrets from .env\n"

for secret_script in src/apps/*/scripts/set-secrets.sh; do
    [ -x "$secret_script" ] || continue
    app="${secret_script#src/apps/}"
    app="${app%/scripts/set-secrets.sh}"
    if [ "$app" = "_template" ]; then continue; fi
    printf "  Resetting secrets for %s...\n" "$app"
    APP="$app" KOSMOS_NAMESPACE="$KOSMOS_NAMESPACE" "$secret_script"
done

# ─── Step 2: Refresh per-app Valkey credentials ──────────────────────────────

printf "\n--- Step 2: Refreshing per-app Valkey credentials\n"

for app_k8s_dir in src/apps/*/k8s; do
    [ -d "$app_k8s_dir" ] || continue
    app="${app_k8s_dir#src/apps/}"
    app="${app%/k8s}"
    if [ "$app" = "_template" ] || [ "$app" = "valkey" ]; then continue; fi
    if [ -x "src/apps/valkey/scripts/set-app-secrets.sh" ]; then
        printf "  Refreshing Valkey credentials for %s...\n" "$app"
        APP="$app" KOSMOS_NAMESPACE="$KOSMOS_NAMESPACE" src/apps/valkey/scripts/set-app-secrets.sh
    fi
done

# ─── Step 3: Restart Valkey to pick up new ACL ───────────────────────────────

printf "\n--- Step 3: Restarting Valkey to pick up new ACL\n"

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout restart statefulset/valkey
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status statefulset/valkey --timeout=120s

# ─── Step 4: Restart dependent app workloads to pick up new Valkey credentials ─

printf "\n--- Step 4: Restarting dependent app workloads to pick up new Valkey credentials\n"

workload_list="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get deployments,statefulsets -o name 2>&1)" || {
    printf "  ERROR: failed to list workloads: %s\n" "$workload_list" >&2
    exit 1
}

while IFS= read -r workload; do
    [ -z "$workload" ] && continue
    name="${workload##*/}"
    if echo "$name" | grep -Eiq '^valkey$'; then continue; fi
    printf "  Restarting %s...\n" "$workload"
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout restart "$workload"
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status "$workload" --timeout=120s
done <<< "$workload_list"

# ─── Step 5: Reset Authentik admin password at runtime ───────────────────────

printf "\n--- Step 5: Resetting Authentik admin password at runtime\n"

KOSMOS_NAMESPACE="$KOSMOS_NAMESPACE" src/apps/authentik/scripts/recover-admin-login.sh

# ─── Step 6: Reset WordPress admin password at runtime ───────────────────────

printf "\n--- Step 6: Resetting WordPress admin password at runtime\n"

pod_name="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get pods -l app.kubernetes.io/name=wordpress --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
if [ -n "$pod_name" ]; then
    printf "  Updating WordPress admin password on pod %s...\n" "$pod_name"
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" exec "$pod_name" -- mkdir -p /tmp/kosmos-seed/artifacts
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" cp "src/apps/wordpress/artifacts/wp-cli.phar" "$pod_name:/tmp/kosmos-seed/artifacts/wp-cli.phar"
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" exec "$pod_name" -- \
        env WP_ADMIN_USER="${WORDPRESS_ADMIN_USER}" WP_ADMIN_PASS="${WORDPRESS_ADMIN_PASSWORD}" \
        bash -lc 'set -euo pipefail; wp_cli=/tmp/kosmos-seed/artifacts/wp-cli.phar; if [ ! -f "$wp_cli" ]; then printf "Missing WP-CLI at %s\n" "$wp_cli" >&2; exit 1; fi; chmod +x "$wp_cli"; wp() { php "$wp_cli" --allow-root --path=/var/www/html "$@"; }; wp user update "$WP_ADMIN_USER" --user_pass="$WP_ADMIN_PASS" --skip-email'
else
    printf "  WordPress pod not running, skipping runtime password reset\n"
fi

# ─── Step 7: Print credentials summary ───────────────────────────────────────

printf "\n--- Step 7: Credentials summary\n"

make creds
