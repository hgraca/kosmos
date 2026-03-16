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
  kubectl --kubeconfig /kubeconfig -n postgresql get statefulset postgresql >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n postgresql rollout status statefulset/postgresql --timeout=180s >/dev/null

READY_REPLICAS="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig -n postgresql get statefulset postgresql -o jsonpath='{.status.readyReplicas}')"

if [[ "${READY_REPLICAS:-0}" -lt 1 ]]; then
  echo "ERROR: PostgreSQL StatefulSet has no ready replicas." >&2
  exit 1
fi

PG_POD="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get pod -n postgresql -l app=postgresql -o jsonpath='{.items[0].metadata.name}')"

if [[ -z "${PG_POD}" ]]; then
  echo "ERROR: No PostgreSQL pod found." >&2
  exit 1
fi

docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig exec -n postgresql "${PG_POD}" -- pg_isready -U "${POSTGRES_USER}" >/dev/null

if docker compose --env-file .env -f .infra/docker-compose.yml ps --services --filter status=running 2>/dev/null | grep -qx "postgresql"; then
  echo "ERROR: Compose postgresql runtime is still running." >&2
  exit 1
fi

echo "OK: PostgreSQL runs on k3s, compose runtime is retired, and pg_isready passes."
