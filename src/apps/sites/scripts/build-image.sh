#!/usr/bin/env bash
# Builds the sites image and imports it into the k3d node, like the website.
# `--no-import` builds only, for callers that ship the image somewhere else.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
IMAGE="${SITES_IMAGE:-talos-cloud-sites:local}"
IMPORTER_IMAGE="${SITES_IMPORTER_IMAGE:-talos-cloud-importer:local}"

case "${1:-}" in
  --no-import) import_to_k3d=0 ;;
  "") import_to_k3d=1 ;;
  *)
    printf 'ERROR: unknown argument: %s\n' "$1" >&2
    exit 2
    ;;
esac

docker build -t "${IMAGE}" src/apps/sites
docker build -f src/apps/sites/Dockerfile.importer -t "${IMPORTER_IMAGE}" src/apps/sites
if [ "$import_to_k3d" = 1 ]; then
  k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"
  echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
  k3d image import "${IMPORTER_IMAGE}" -c "${K3D_CLUSTER}"
  echo "Imported ${IMPORTER_IMAGE} into ${K3D_CLUSTER}"
else
  echo "Built ${IMAGE}"
  echo "Built ${IMPORTER_IMAGE}"
fi
