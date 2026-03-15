#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

set -a
source "${ENV_FILE}"
set +a

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

k3s_kubectl() {
  docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig "$@"
}

if ! k3s_kubectl -n nextcloud get deployment nextcloud-app >/dev/null 2>&1; then
  echo "Nextcloud k3s deployment is missing. Run make .init-k8s first." >&2
  exit 1
fi

k3s_kubectl -n nextcloud rollout status deployment/nextcloud-app --timeout=300s >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  status_json="$(
    k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ status --output=json 2>/dev/null || true
  )"
  if printf '%s' "${status_json}" | grep -q '"installed":true'; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "Nextcloud not installed after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

if k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:list 2>/dev/null | grep -qE '^  - calendar:'; then
  echo "Nextcloud Calendar app is already installed and enabled."
  exit 0
fi

install_output="$({ k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:install calendar; } 2>&1 || true)"
if printf '%s' "${install_output}" | grep -qiE 'not found on the appstore|could not download app'; then
  echo "WARNING: Nextcloud Calendar app is unavailable on appstore for this runtime; skipping Calendar bootstrap."
  exit 0
fi

k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:enable calendar >/dev/null 2>&1 || true

VERIFY_ATTEMPTS=20
VERIFY_SLEEP_SECONDS=2
for ((i=1; i<=VERIFY_ATTEMPTS; i++)); do
  if k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:list 2>/dev/null | grep -qE '^  - calendar:'; then
    break
  fi

  if [[ $i -eq ${VERIFY_ATTEMPTS} ]]; then
    echo "Failed to verify that Nextcloud Calendar app is enabled." >&2
    exit 1
  fi

  sleep "${VERIFY_SLEEP_SECONDS}"
done

echo "Nextcloud Calendar app is installed and enabled."
