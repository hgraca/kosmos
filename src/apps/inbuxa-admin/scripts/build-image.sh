#!/usr/bin/env bash
# Builds the themed Inbuxa Admin image and imports it into the k3d node.
# `--no-import` builds only, for a remote environment that imports over SSH.
#
# The token sheet (and its --tc-* aliases), the shared cookie reader and the
# brand assets are derived from src/design-system before the build, so none of
# them is committed; the rest of the theme is the app's own files.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
# The reference the Deployment renders, byte for byte.
IMAGE="${INBUXA_ADMIN_IMAGE:-docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32}"
APP_DIR="src/apps/inbuxa-admin"
BUILD_DIR="${APP_DIR}/build"
BRAND="src/design-system/assets/brand"
KUBECTL=(kubectl --kubeconfig ".kube/config")

case "${1:-}" in
  --no-import) import_to_k3d=0 ;;
  "") import_to_k3d=1 ;;
  *)
    printf 'ERROR: unknown argument: %s\n' "$1" >&2
    exit 2
    ;;
esac

mkdir -p "$BUILD_DIR"
node src/design-system/build.mjs --out "${BUILD_DIR}/talos-cloud-tokens.css"
node "${APP_DIR}/app/tools/alias-tokens.mjs" "${BUILD_DIR}/talos-cloud-tokens.css"
cp src/design-system/js/talos-cloud-theme-cookie.js "${BUILD_DIR}/talos-cloud-theme.js"
cat "${APP_DIR}/app/talos-cloud-theme-sync.js" >> "${BUILD_DIR}/talos-cloud-theme.js"

# Brand assets from the shared design system, overwritten onto the console's
# static files by the Dockerfile.
for asset in \
  "icon/favicon.svg:talos-cloud-favicon.svg" \
  "icon/apple-touch-icon-180.png:talos-cloud-apple-touch-icon.png" \
  "icon/icon-192.png:talos-cloud-icon-192.png" \
  "icon/icon-512.png:talos-cloud-icon-512.png"; do
  cp "${BRAND}/${asset%%:*}" "${BUILD_DIR}/${asset##*:}"
done

docker build -t "${IMAGE}" "$APP_DIR"

if [ "$import_to_k3d" = 1 ]; then
  k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"

  # A rebuilt image under the same tag is invisible to kubelet.
  if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" get deployment inbuxa-admin >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" rollout restart deployment/inbuxa-admin >/dev/null
  fi

  echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
else
  echo "Built ${IMAGE}"
fi
