#!/usr/bin/env bash
# Builds the seeder image and imports it into the k3d node. The context is the
# repository root: the image carries the seed and the site template it writes.
# `--no-import` builds only, for callers that ship the image somewhere else.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
IMAGE="${SEEDER_IMAGE:-talos-cloud-seeder:local}"

case "${1:-}" in
  --no-import) import_to_k3d=0 ;;
  "") import_to_k3d=1 ;;
  *)
    printf 'ERROR: unknown argument: %s\n' "$1" >&2
    exit 2
    ;;
esac

docker build -f src/apps/seeder/Dockerfile -t "${IMAGE}" .
if [ "$import_to_k3d" = 1 ]; then
  k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"
  echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
else
  echo "Built ${IMAGE}"
fi
