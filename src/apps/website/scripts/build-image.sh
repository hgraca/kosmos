#!/usr/bin/env bash
# Builds the site image on the host and imports it into the k3d node, because the
# platform has no registry yet. Run before `make apply APP=website`.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-kosmos}"
IMAGE="${WEBSITE_IMAGE:-kosmos-website:local}"
APP_DIR="src/apps/website"

if [ ! -f "${APP_DIR}/site/package-lock.json" ]; then
    echo "Missing ${APP_DIR}/site/package-lock.json — run 'npm install' in ${APP_DIR}/site" >&2
    exit 1
fi

docker build -t "${IMAGE}" "${APP_DIR}"
k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"
echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
