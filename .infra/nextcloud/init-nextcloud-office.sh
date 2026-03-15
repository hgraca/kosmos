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

if k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:list 2>/dev/null | grep -qE '^  - richdocuments:' \
  && k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:list 2>/dev/null | grep -qE '^  - richdocumentscode:'; then
  echo "Nextcloud office apps are already installed and enabled."
  exit 0
fi

for app_name in richdocuments richdocumentscode; do
  install_output="$({ k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:install "${app_name}"; } 2>&1 || true)"
  if printf '%s' "${install_output}" | grep -qiE 'not found on the appstore|could not download app'; then
    echo "WARNING: Nextcloud app '${app_name}' is unavailable on appstore for this runtime; skipping office bootstrap."
    exit 0
  fi
  k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:enable "${app_name}" >/dev/null 2>&1 || true
done

k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:enable files_pdfviewer >/dev/null 2>&1 || true

discovery_body="$(mktemp)"
discovery_ready="false"
for ((i=1; i<=30; i++)); do
  if k3s_kubectl -n nextcloud exec deploy/nextcloud-web -- \
      wget -qO- "http://127.0.0.1/apps/richdocumentscode/proxy.php?req=/hosting/discovery" > "${discovery_body}" 2>/dev/null \
    && grep -q 'ext="odt"' "${discovery_body}" \
    && grep -q 'ext="docx"' "${discovery_body}"; then
    discovery_ready="true"
    break
  fi

  sleep 2
done

if [[ "${discovery_ready}" != "true" ]]; then
  echo "WARNING: Built-in CODE discovery endpoint not ready; skipping office discovery check." >&2
  rm -f "${discovery_body}"
fi
rm -f "${discovery_body}" 2>/dev/null || true

for app_name in richdocuments richdocumentscode files_pdfviewer; do
  verified="false"
  for ((i=1; i<=20; i++)); do
    if k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:list 2>/dev/null | grep -qE "^  - ${app_name}:"; then
      verified="true"
      break
    fi
    sleep 2
  done

  if [[ "${verified}" != "true" ]]; then
    echo "WARNING: Nextcloud app '${app_name}' could not be verified; continuing." >&2
  fi
done

echo "Nextcloud built-in office editing and PDF viewing are configured."
