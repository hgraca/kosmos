#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source .env

K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"
EXPECTED_IMAGE="registry:5000/kosmos/vector:0.38.0-alpine"

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get namespace vector >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n vector get deployment vector >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n vector rollout status deployment/vector --timeout=180s >/dev/null

READY_REPLICAS="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n vector get deployment vector -o jsonpath='{.status.readyReplicas}')"

if [[ "${READY_REPLICAS:-0}" -lt 1 ]]; then
  echo "ERROR: Vector deployment has no ready replicas." >&2
  exit 1
fi

DEPLOY_IMAGE="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n vector get deployment vector -o jsonpath='{.spec.template.spec.containers[0].image}')"

if [[ "${DEPLOY_IMAGE}" != "${EXPECTED_IMAGE}" ]]; then
  echo "ERROR: Vector deployment image is ${DEPLOY_IMAGE}, expected ${EXPECTED_IMAGE}." >&2
  exit 1
fi

if ! grep -q '/logs/traefik.\*\.log' .infra/crowdsec/acquis.yml; then
  echo "ERROR: CrowdSec acquis contract for traefik log files is missing." >&2
  exit 1
fi

echo "OK: Vector runs on k3s and CrowdSec log contract is preserved."
