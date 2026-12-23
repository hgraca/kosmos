#!/usr/bin/env bash
# Rebuilds the sites image and rolls the deployments that run it.
#
# `make up` builds and imports the image only while it creates the cluster, and
# the manifest pulls `talos-cloud-sites:local` never: a changed server never reaches a
# running pod on its own. This is that missing step — build, import, and replace
# the pods so they start on the image just imported.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
# The tag every manifest requests, and the one the kubelet keeps a copy of: a
# different tag would be imported and then never started.
IMAGE="talos-cloud-sites:local"
NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig "${TALOS_CLOUD_KUBECONFIG:-${ROOT}/.kube/config}")

docker build -t "${IMAGE}" "${ROOT}/src/apps/sites"
k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"

for deployment in sites sites-sessions sites-storage sites-sync; do
    "${KUBECTL[@]}" -n "${NAMESPACE}" rollout restart "deployment/${deployment}"
done
for deployment in sites sites-sessions sites-storage sites-sync; do
    "${KUBECTL[@]}" -n "${NAMESPACE}" rollout status "deployment/${deployment}" --timeout=180s
done

echo "Rebuilt and rolled ${IMAGE} in ${K3D_CLUSTER}"
