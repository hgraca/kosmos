#!/usr/bin/env bash
# Builds smtp4dev's themed image and imports it into the k3d node.
#
# The token sheet is generated from src/design-system before the build, so it
# is not committed; the rest of the theme is the app's own files.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
# The reference the Deployment renders, byte for byte.
IMAGE="${SMTP4DEV_IMAGE:-docker.io/library/talos-cloud-smtp4dev:3.16.1}"
APP_DIR="src/apps/smtp4dev"
BUILD_DIR="${APP_DIR}/build"
KUBECTL=(kubectl --kubeconfig ".kube/config")

mkdir -p "$BUILD_DIR"
node src/design-system/build.mjs --out "${BUILD_DIR}/talos-cloud-tokens.css"
cp src/design-system/js/talos-cloud-theme-cookie.js "${BUILD_DIR}/talos-cloud-theme.js"

docker build -t "${IMAGE}" "$APP_DIR"
k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"

# A rebuilt image under the same tag is invisible to kubelet.
if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" get deployment smtp4dev >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" rollout restart deployment/smtp4dev >/dev/null
fi

echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
