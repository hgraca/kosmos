#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source .env

K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"
EXPECTED_DEMO_IMAGE="registry:5000/kosmos/demo-nginx:1.29.2-alpine"

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get nodes >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n demo get deployment demo >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n demo get svc demo >/dev/null

DEPLOY_IMAGE="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig -n demo get deployment demo -o jsonpath='{.spec.template.spec.containers[0].image}')"

if [[ "${DEPLOY_IMAGE}" != "${EXPECTED_DEMO_IMAGE}" ]]; then
  echo "ERROR: demo deployment image is ${DEPLOY_IMAGE}, expected ${EXPECTED_DEMO_IMAGE}." >&2
  exit 1
fi

echo "OK: local k3s and demo workload are healthy."
