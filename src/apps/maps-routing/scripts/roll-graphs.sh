#!/usr/bin/env bash
# Watches the atomically swapped current graph link and rolls each routing
# engine Deployment when the graph version changes. A running OSRM process
# keeps its mmap'd graph files, so a rebuild reaches it only through a new pod.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
DATA_DIR="${MAPS_ROUTING_DATA_DIR:-/data}"
KUBECTL=(kubectl)
if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi

fail() {
    echo "Maps routing graph roll: $*" >&2
    exit 1
}

version="$(readlink "${DATA_DIR}/current" 2>/dev/null || true)"
[ -n "$version" ] || fail "no current graph link in ${DATA_DIR}"

deployment_present() { # <name>; 1 only for a genuine NotFound
    local err
    if err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "$1" -o name 2>&1 >/dev/null)"; then
        return 0
    fi
    case "${err}" in
        *"not found"* | *NotFound*) return 1 ;;
        *) fail "could not read deployment $1: ${err}" ;;
    esac
}

for profile in car bicycle foot; do
    deployment="maps-routing-${profile}"
    if ! deployment_present "$deployment"; then
        continue
    fi
    json="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "$deployment" -o json 2>/dev/null)" ||
        fail "could not read deployment ${deployment}"
    running="$(jq -r '.spec.template.metadata.annotations["talos-cloud-graph-version"] // ""' <<<"$json")"
    if [ "${running}" != "${version}" ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment "$deployment" --type merge -p \
            "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-graph-version\":\"${version}\"}}}}}" >/dev/null ||
            fail "could not roll ${deployment} onto ${version}"
        echo "    rolled ${deployment} onto ${version}"
    fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status "deployment/${deployment}" --timeout=600s >/dev/null ||
        fail "${deployment} did not become ready on ${version}"
done

echo "Maps routing graph versions converged"
