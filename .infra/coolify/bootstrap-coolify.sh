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
if [[ -f "${RUNTIME_ENV_FILE}" ]]; then
  set -a
  source "${RUNTIME_ENV_FILE}"
  set +a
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

ATTEMPTS=30
SLEEP_SECONDS=2

for ((i=1; i<=ATTEMPTS; i++)); do
  if k3s_kubectl -n coolify exec deploy/coolify -- php artisan --version >/dev/null 2>&1; then
    break
  fi

  sleep "${SLEEP_SECONDS}"
  if [[ ${i} -eq ${ATTEMPTS} ]]; then
    echo "Coolify was not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

k3s_kubectl -n coolify exec deploy/coolify -- \
  php artisan tinker --execute='if (\App\Models\User::count() === 0) { \App\Models\User::create(["name" => env("ROOT_USERNAME", "admin"), "email" => env("ROOT_USER_EMAIL", "admin@kosmos.local"), "password" => \Illuminate\Support\Facades\Hash::make(env("ROOT_USER_PASSWORD", "CoolifyAdmin1!")), "email_verified_at" => now()]); } echo \App\Models\User::count();' >/dev/null

user_count="$(k3s_kubectl -n coolify exec deploy/coolify -- php artisan tinker --execute='echo \App\Models\User::count();' | tail -n 1 | tr -d '\r')"
if [[ -z "${user_count}" || "${user_count}" -lt 1 ]]; then
  echo "Coolify root bootstrap failed; no user found in database" >&2
  exit 1
fi

echo "Coolify root bootstrap ensured (${user_count} user(s) present)."
