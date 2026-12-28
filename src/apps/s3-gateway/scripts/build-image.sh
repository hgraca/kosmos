#!/usr/bin/env bash
# Builds the S3 gateway image and imports it into the k3d node.
# `--no-import` builds only, for callers that ship the image somewhere else.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
IMAGE="${S3_GATEWAY_IMAGE:-talos-cloud-s3-gateway:local}"

case "${1:-}" in
  --no-import) import_to_k3d=0 ;;
  "") import_to_k3d=1 ;;
  *)
    printf 'ERROR: unknown argument: %s\n' "$1" >&2
    exit 2
    ;;
esac

docker build -f src/apps/s3-gateway/Dockerfile -t "${IMAGE}" src/apps/s3-gateway
if [ "$import_to_k3d" = 1 ]; then
  k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"
  echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
else
  echo "Built ${IMAGE}"
fi
