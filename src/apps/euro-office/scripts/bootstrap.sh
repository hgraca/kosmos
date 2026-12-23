#!/usr/bin/env bash
# Waits for the editors to answer.
#
# The manifests are applied and return immediately; the first start regenerates
# the font cache, which on one core takes minutes. Everything that uses the
# office — the drive's seed, which configures and then checks the connection —
# runs right after this app, so the wait belongs here rather than in each
# consumer.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Euro-Office bootstrap: $*" >&2
    exit 1
}

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment euro-office || fail "euro-office deployment did not appear"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/euro-office --timeout=1800s >/dev/null ||
    fail "the document server did not become ready"

PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
echo "Euro-Office is ready at https://office.${PLATFORM_DOMAIN}"
