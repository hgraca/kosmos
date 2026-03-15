#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
RUNTIME_ENV_FILE="${STORAGE_PATH:-/tmp}/openbao/compose.runtime.env"
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

set -a
source "${ENV_FILE}"
set +a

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

if ! k3s_kubectl -n wordpress get deployment wordpress >/dev/null 2>&1; then
  echo "WordPress k3s deployment is missing. Run make .init-k8s first." >&2
  exit 1
fi

k3s_kubectl -n wordpress rollout status deployment/mariadb --timeout=180s >/dev/null
k3s_kubectl -n wordpress rollout status deployment/wordpress --timeout=180s >/dev/null

WORDPRESS_DB_PASSWORD="${KOSMOS_SECRET_WORDPRESS_DB_PASSWORD:-${WORDPRESS_DB_PASSWORD:-${KOSMOS_SECRET_POSTGRES_PASSWORD:-${POSTGRES_PASSWORD:-}}}}"
WORDPRESS_ADMIN_PASSWORD="${KOSMOS_SECRET_WORDPRESS_ADMIN_PASSWORD:-${WORDPRESS_ADMIN_PASSWORD:-${KOSMOS_SSO_PASSWORD:-}}}"
AUTHENTIK_WORDPRESS_CLIENT_SECRET="${KOSMOS_SECRET_AUTHENTIK_WORDPRESS_CLIENT_SECRET:-${AUTHENTIK_WORDPRESS_CLIENT_SECRET:-}}"
AUTHENTIK_REGISTRATION_API_TOKEN="${KOSMOS_SECRET_AUTHENTIK_REGISTRATION_API_TOKEN:-${AUTHENTIK_REGISTRATION_API_TOKEN:-}}"

k3s_kubectl -n wordpress exec deploy/wordpress -- env \
  WORDPRESS_SITE_URL="https://www.kosmos.local" \
  WORDPRESS_SITE_TITLE="${WORDPRESS_SITE_TITLE:-Kosmos}" \
  WORDPRESS_ADMIN_USER="${WORDPRESS_ADMIN_USER:-${KOSMOS_SSO_USER}}" \
  WORDPRESS_ADMIN_PASSWORD="${WORDPRESS_ADMIN_PASSWORD}" \
  WORDPRESS_ADMIN_EMAIL="${WORDPRESS_ADMIN_EMAIL:-${KOSMOS_SSO_EMAIL}}" \
  WORDPRESS_DB_HOST="mariadb.wordpress.svc.cluster.local:3306" \
  WORDPRESS_DB_NAME="${WORDPRESS_DB_NAME:-wordpress}" \
  WORDPRESS_DB_USER="${WORDPRESS_DB_USER:-wordpress}" \
  WORDPRESS_DB_PASSWORD="${WORDPRESS_DB_PASSWORD}" \
  AUTHENTIK_WORDPRESS_CLIENT_ID="${AUTHENTIK_WORDPRESS_CLIENT_ID}" \
  AUTHENTIK_WORDPRESS_CLIENT_SECRET="${AUTHENTIK_WORDPRESS_CLIENT_SECRET}" \
  AUTHENTIK_REGISTRATION_URL="${AUTHENTIK_REGISTRATION_URL:-https://authentik.kosmos.local/if/flow/default-enrollment-flow/}" \
  WORDPRESS_MENU_PROFILE_URL="${WORDPRESS_MENU_PROFILE_URL:-}" \
  WORDPRESS_MENU_REGISTER_URL="${WORDPRESS_MENU_REGISTER_URL:-}" \
  WORDPRESS_REGISTER_PAGE_SLUG="${WORDPRESS_REGISTER_PAGE_SLUG:-register}" \
  AUTHENTIK_REGISTRATION_API_BASE_URL="${AUTHENTIK_REGISTRATION_API_BASE_URL:-https://authentik.kosmos.local}" \
  AUTHENTIK_REGISTRATION_API_TOKEN="${AUTHENTIK_REGISTRATION_API_TOKEN}" \
  AUTHENTIK_REGISTRATION_GROUP_SLUG="${AUTHENTIK_REGISTRATION_GROUP_SLUG:-kosmos-users}" \
  WORDPRESS_BOOTSTRAP_VERSION="4" \
  WORDPRESS_BOOTSTRAP_ROOT="/bootstrap" \
  bash /bootstrap/bootstrap-wordpress.sh
