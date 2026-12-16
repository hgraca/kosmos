#!/usr/bin/env bash
# Waits for a HelmChart-created workload before rollout status: the chart
# controller creates it asynchronously, and rollout status fails while absent.
# Callers define KUBECTL=(kubectl --kubeconfig ".kube/config").
wait_for_workload() {
    local namespace="$1" kind="$2" name="$3" timeout="${4:-180}" waited=0
    while ! "${KUBECTL[@]}" -n "$namespace" get "$kind" "$name" >/dev/null 2>&1; do
        [ "$waited" -lt "$timeout" ] || return 1
        sleep 2
        waited=$((waited + 2))
    done
}
