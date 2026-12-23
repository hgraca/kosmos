#!/usr/bin/env bash
# Builds smtp4dev's themed image and imports it into the k3d node.
#
# The token sheet is generated from src/design-system before the build, so it
# is not committed; the rest of the theme is the app's own files.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-kosmos}}"
# The reference the Deployment renders, byte for byte.
IMAGE="${SMTP4DEV_IMAGE:-docker.io/library/kosmos-smtp4dev:3.16.1}"
APP_DIR="src/apps/smtp4dev"
BUILD_DIR="${APP_DIR}/build"
KUBECTL=(kubectl --kubeconfig ".kube/config")

mkdir -p "$BUILD_DIR"
node src/design-system/build.mjs --out "${BUILD_DIR}/kosmos-tokens.css"
cp src/design-system/js/kosmos-theme-cookie.js "${BUILD_DIR}/kosmos-theme.js"

docker build -t "${IMAGE}" "$APP_DIR"
k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"

# A rebuilt image under the same tag is invisible to kubelet.
if "${KUBECTL[@]}" -n "${KOSMOS_NAMESPACE:-${PLATFORM_NAME:-kosmos}}" get deployment smtp4dev >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "${KOSMOS_NAMESPACE:-${PLATFORM_NAME:-kosmos}}" rollout restart deployment/smtp4dev >/dev/null
fi

echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
