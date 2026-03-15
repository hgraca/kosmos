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

RUNTIME_ENV_FILE="${STORAGE_PATH}/openbao/compose.runtime.env"
PATCH_FILE="${ROOT_DIR}/.infra/coolify/patches/0001-trusted-header-autologin.patch"

if [[ ! -f "${PATCH_FILE}" ]]; then
  echo "Missing patch file at ${PATCH_FILE}" >&2
  exit 1
fi

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

k3s_kubectl() {
  docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig "$@"
}

if ! k3s_kubectl -n coolify get deployment coolify >/dev/null 2>&1; then
  echo "Coolify k3s deployment is missing. Run make .init-k8s first." >&2
  exit 1
fi

k3s_kubectl -n coolify rollout status deployment/coolify --timeout=180s >/dev/null

coolify_pod="$(k3s_kubectl -n coolify get pods -l app=coolify,role=app -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
if [[ -z "${coolify_pod}" ]]; then
  echo "Could not resolve Coolify pod name" >&2
  exit 1
fi

MIDDLEWARE_FILE="/var/www/html/app/Http/Middleware/AuthenticateFromTrustedHeader.php"

already_applied="$(k3s_kubectl -n coolify exec "${coolify_pod}" -- sh -lc "test -f '${MIDDLEWARE_FILE}' && echo yes || echo no" 2>/dev/null || echo no)"

if [[ "${already_applied}" == "yes" ]]; then
  echo "Coolify patch already applied."
  exit 0
fi

MIDDLEWARE_B64="$(base64 -w 0 "${ROOT_DIR}/.infra/coolify/patches/AuthenticateFromTrustedHeader.php" 2>/dev/null || \
  awk '/^+++ b\/app\/Http\/Middleware\/AuthenticateFromTrustedHeader.php/{found=1;next} found && /^+/{sub(/^\+/,""); print} found && /^diff /{exit}' \
  "${ROOT_DIR}/.infra/coolify/patches/0001-trusted-header-autologin.patch" | base64 -w 0)"

k3s_kubectl -n coolify exec "${coolify_pod}" -- \
  sh -lc "echo '${MIDDLEWARE_B64}' | base64 -d > '${MIDDLEWARE_FILE}' && echo 'Middleware file created.'"

k3s_kubectl -n coolify exec "${coolify_pod}" -- \
  sh -lc "grep -q 'AuthenticateFromTrustedHeader' /var/www/html/app/Http/Kernel.php || sed -i 's|\\\\App\\\\Http\\\\Middleware\\\\VerifyCsrfToken::class,|\\\\App\\\\Http\\\\Middleware\\\\VerifyCsrfToken::class,\n            \\\\App\\\\Http\\\\Middleware\\\\AuthenticateFromTrustedHeader::class,|' /var/www/html/app/Http/Kernel.php && echo 'Kernel.php updated.'"

k3s_kubectl -n coolify rollout restart deployment/coolify >/dev/null
k3s_kubectl -n coolify rollout status deployment/coolify --timeout=120s >/dev/null
echo "Coolify patch applied."
