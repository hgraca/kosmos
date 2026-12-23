#!/usr/bin/env bash
# Waits for the routing engines to answer.
#
# The data is built by `scripts/set-config.sh` before the manifests are applied,
# so the pods start against finished graphs rather than restarting while they
# are being built. A rebuilt graph marks the deployments for a restart here.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Maps routing bootstrap: $*" >&2
    exit 1
}

common_dir="$(git rev-parse --git-common-dir)"
case "$common_dir" in
    /*) ;;
    *) common_dir="$(cd "$common_dir" && pwd)" ;;
esac
ROOT="${TALOS_CLOUD_PROJECT_ROOT:-$(dirname "$common_dir")}"
marker="${ROOT}/storage/maps-routing/.rebuilt"

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
for profile in car bicycle foot; do
    deployment="maps-routing-${profile}"
    wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment "$deployment" ||
        fail "${deployment} deployment did not appear"
done

if [ -f "$marker" ]; then
    for profile in car bicycle foot; do
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart "deployment/maps-routing-${profile}" >/dev/null ||
            fail "could not restart the ${profile} routing engine on rebuilt graphs"
    done
    rm -f "$marker"
fi

for profile in car bicycle foot; do
    deployment="maps-routing-${profile}"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status "deployment/${deployment}" --timeout=900s >/dev/null ||
        fail "the ${profile} routing engine did not become ready"
done

PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
echo "Maps routing is ready at https://routing.${PLATFORM_DOMAIN}"
