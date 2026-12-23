#!/usr/bin/env bash
# Builds the sites image and imports it into the k3d node, like the website.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
IMAGE="${SITES_IMAGE:-talos-cloud-sites:local}"

docker build -t "${IMAGE}" src/apps/sites
k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"
echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
