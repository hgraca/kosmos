#!/usr/bin/env bash
set -euo pipefail

source .env

if [[ -z "${STORAGE_PATH:-}" ]]; then
  echo "ERROR: STORAGE_PATH must be set in .env" >&2
  exit 1
fi

K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n traefik get deployment traefik >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n traefik rollout status deployment/traefik --timeout=180s >/dev/null

READY_REPLICAS="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n traefik get deployment traefik -o jsonpath='{.status.readyReplicas}')"

if [[ "${READY_REPLICAS:-0}" -lt 1 ]]; then
  echo "ERROR: Traefik deployment has no ready replicas." >&2
  exit 1
fi

for ((i=1; i<=30; i++)); do
  code="$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure \
    --connect-timeout 5 --max-time 10 "https://127.0.0.2/api/rawdata" 2>/dev/null || true)"
  if [[ "${code}" -eq 200 ]]; then
    break
  fi
  if [[ "$i" -eq 30 ]]; then
    echo "ERROR: Traefik API not reachable at https://127.0.0.2/api/rawdata (HTTP ${code})." >&2
    exit 1
  fi
  sleep 2
done

if docker compose --env-file .env -f .infra/docker-compose.yml ps --services --filter status=running 2>/dev/null | grep -qx "traefik"; then
  echo "ERROR: Compose traefik runtime is still running." >&2
  exit 1
fi

echo "OK: Traefik runs on k3s, compose runtime is retired, and API is reachable."
