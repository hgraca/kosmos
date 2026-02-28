#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
K3D_CLUSTER_NAME="kosmos-local"
SKOPEO_IMAGE="quay.io/skopeo/stable:v1.16.1"
DEMO_IMAGE_SOURCE="docker://docker.io/library/nginx:1.29.2-alpine"
DEMO_IMAGE_FALLBACK_SOURCE="docker-daemon:fholzer/nginx-brotli:v1.28.0"
DEMO_IMAGE_TARGET="docker://registry:5000/kosmos/demo-nginx:1.29.2-alpine"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d k3s registry >/dev/null

for ((i=1; i<=30; i++)); do
  if docker run --rm --network kosmos_app_net curlimages/curl:8.14.1 -fsS http://registry:5000/v2/ >/dev/null 2>&1; then
    break
  fi
  if [[ "$i" -eq 30 ]]; then
    echo "Local registry was not ready after 30 attempts" >&2
    exit 1
  fi
  sleep 2
done

if ! docker run --rm --network kosmos_app_net "${SKOPEO_IMAGE}" inspect --tls-verify=false "${DEMO_IMAGE_TARGET}" >/dev/null 2>&1; then
  if ! docker run --rm --network kosmos_app_net "${SKOPEO_IMAGE}" copy --all --dest-tls-verify=false "${DEMO_IMAGE_SOURCE}" "${DEMO_IMAGE_TARGET}" >/dev/null 2>&1; then
    docker run --rm --network kosmos_app_net -v /var/run/docker.sock:/var/run/docker.sock "${SKOPEO_IMAGE}" \
      copy --all --dest-tls-verify=false "${DEMO_IMAGE_FALLBACK_SOURCE}" "${DEMO_IMAGE_TARGET}" >/dev/null
  fi
fi

if ! docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock -v /var/run/docker.sock:/var/run/docker.sock "${K3D_IMAGE}" k3d cluster list | grep -q "${K3D_CLUSTER_NAME}"; then
  docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "${ROOT_DIR}/.infra/k8s/registries.yaml:/k3d/registries.yaml:ro" \
    "${K3D_IMAGE}" \
    k3d cluster create "${K3D_CLUSTER_NAME}" \
    --wait \
    --agents 1 \
    --network kosmos_app_net \
    --registry-config /k3d/registries.yaml \
    --k3s-arg '--tls-san=localhost2@server:*' \
    --k3s-arg '--tls-san=127.0.0.2@server:*' \
    --k3s-arg '--disable=traefik@server:*' \
    --k3s-arg '--disable=servicelb@server:*' >/dev/null
fi

docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock -v /var/run/docker.sock:/var/run/docker.sock "${K3D_IMAGE}" \
  k3d kubeconfig get "${K3D_CLUSTER_NAME}" > "${KUBECONFIG_PATH}"

sed -i 's#https://0.0.0.0:#https://localhost2:#' "${KUBECONFIG_PATH}"

ATTEMPTS=90
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig get nodes >/dev/null 2>&1; then
    break
  fi
  if [[ "$i" -eq "${ATTEMPTS}" ]]; then
    echo "k3s API was not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
  sleep "${SLEEP_SECONDS}"
done

docker run --rm --network host --add-host localhost2:127.0.0.1 \
  -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
  -v "${ROOT_DIR}/.infra/k8s:/manifests:ro" \
  "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /manifests/apps/demo/namespace.yaml >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 \
  -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
  -v "${ROOT_DIR}/.infra/k8s:/manifests:ro" \
  "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /manifests/apps/demo/deployment.yaml -f /manifests/apps/demo/service.yaml >/dev/null

echo "k3d bootstrap complete."
