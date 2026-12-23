#!/usr/bin/env bash
# Waits for the Talk high-performance backend and TURN server to answer.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Talk bootstrap: $*" >&2
    exit 1
}

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment talk || fail "talk deployment did not appear"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/talk --timeout=300s >/dev/null ||
    fail "the Talk high-performance backend did not become ready"
wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment talk-turn || fail "talk-turn deployment did not appear"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/talk-turn --timeout=300s >/dev/null ||
    fail "the Talk TURN server did not become ready"

echo "Talk is ready at wss://signaling.talos-cloud.local"
