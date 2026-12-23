#!/usr/bin/env bash

set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-${PLATFORM_NAME:-kosmos}}"
# The per-app scripts read this to decide what an environment gets — smtp4dev, a
# template password, a break-glass fallback. A reset must never re-seed an app
# as if it ran somewhere else, and a value given on the command line is not
# exported by the shell.
KOSMOS_ENV="${KOSMOS_ENV:-local}"
export KOSMOS_ENV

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

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout restart deployment/valkey
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status deployment/valkey --timeout=120s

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

# ─── Step 4b: Reset Keycloak realm user passwords ────────────────────────────
# After the restarts, so the pod authenticates with the secrets just written.

printf "\n--- Step 4b: Resetting Keycloak realm user passwords\n"

if [ -x "src/apps/keycloak/scripts/reset-users.sh" ]; then
    KOSMOS_NAMESPACE="$KOSMOS_NAMESPACE" KOSMOS_ENV="$KOSMOS_ENV" src/apps/keycloak/scripts/reset-users.sh
fi

# ─── Step 5: Print credentials summary ───────────────────────────────────────

printf "\n--- Step 5: Credentials summary\n"

make creds
