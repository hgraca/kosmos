#!/usr/bin/env bash
# Builds the seeder image and imports it into the k3d node. The context is the
# repository root: the image carries the seed and the site template it writes.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
IMAGE="${SEEDER_IMAGE:-talos-cloud-seeder:local}"

docker build -f src/apps/seeder/Dockerfile -t "${IMAGE}" .
k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"
echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
