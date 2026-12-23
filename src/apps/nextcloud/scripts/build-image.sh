#!/usr/bin/env bash
# Builds the Nextcloud image and imports it into the k3d node.
#
# Two of the inputs are derived, so neither is committed:
#
#   - the token sheet, generated from src/design-system, and the channel
#     triplets Nextcloud's overlays need, computed from that sheet;
#   - the platform's CA, because `user_oidc` fetches the issuer over TLS and the
#     issuer's certificate is the one `make certificates` minted on this machine.
set -euo pipefail

K3D_CLUSTER="${K3D_CLUSTER:-${PLATFORM_NAME:-talos-cloud}}"
# The fully-qualified name the chart renders for `library/talos-cloud-nextcloud`, so
# the imported image is the one the pod asks for.
IMAGE="${NEXTCLOUD_IMAGE:-docker.io/library/talos-cloud-nextcloud:35-apache}"
APP_DIR="src/apps/nextcloud/app"
BUILD_DIR="src/apps/nextcloud/build"
KUBECTL=(kubectl --kubeconfig ".kube/config")

node src/design-system/build.mjs --out "${APP_DIR}/talos_cloud_theme/css/talos-cloud-tokens.css"
node "${APP_DIR}/tools/rgb-vars.mjs" \
    "${APP_DIR}/talos_cloud_theme/css/talos-cloud-tokens.css" \
    "${APP_DIR}/talos_cloud_theme/css/talos-cloud-rgb.css" \
    "${APP_DIR}/talos_cloud_theme/css/talos-cloud.css"
mkdir -p "${APP_DIR}/talos_cloud_theme/js"
cp src/design-system/js/talos-cloud-theme-cookie.js "${APP_DIR}/talos_cloud_theme/js/talos-cloud-theme.js"

mkdir -p "$BUILD_DIR"
# `make up` builds images before it applies anything, and the certificates are
# minted inside `apply` — so a cold checkout reaches this line with no CA. It is
# the same step apply would take, run here because the image needs it first.
ca_root="$(mkcert -CAROOT 2>/dev/null || true)"
if [ -z "$ca_root" ] || [ ! -f "${ca_root}/rootCA.pem" ]; then
    make certificates >/dev/null || {
        echo "FATAL: could not mint the local CA the image has to trust" >&2
        exit 1
    }
    ca_root="$(mkcert -CAROOT)"
fi
cp "${ca_root}/rootCA.pem" "${BUILD_DIR}/talos-cloud-rootCA.crt"

docker build -t "${IMAGE}" src/apps/nextcloud
k3d image import "${IMAGE}" -c "${K3D_CLUSTER}"

# A rebuilt image under the same tag is invisible to kubelet, which compares the
# tag it was given, not the content behind it.
if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" get deployment nextcloud >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" rollout restart deployment/nextcloud >/dev/null
fi

echo "Imported ${IMAGE} into ${K3D_CLUSTER}"
