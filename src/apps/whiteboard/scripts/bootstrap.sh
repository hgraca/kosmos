#!/usr/bin/env bash
# Waits for the Whiteboard collaboration server to answer.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Whiteboard bootstrap: $*" >&2
    exit 1
}

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment whiteboard || fail "whiteboard deployment did not appear"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/whiteboard --timeout=300s >/dev/null ||
    fail "the whiteboard collaboration server did not become ready"

echo "Whiteboard is ready at https://whiteboard.talos-cloud.local"
