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

if [[ -z "${AUTHENTIK_NEXTCLOUD_CLIENT_ID:-}" || -z "${AUTHENTIK_NEXTCLOUD_CLIENT_SECRET:-}" ]]; then
  echo "AUTHENTIK_NEXTCLOUD_CLIENT_ID/AUTHENTIK_NEXTCLOUD_CLIENT_SECRET must be set in .env" >&2
  exit 1
fi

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

ATTEMPTS=120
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

k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:install sociallogin >/dev/null 2>&1 || true
k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- php occ app:enable sociallogin >/dev/null 2>&1 || true

AUTHENTIK_NEXTCLOUD_CLIENT_SECRET_RESOLVED="${KOSMOS_SECRET_AUTHENTIK_NEXTCLOUD_CLIENT_SECRET:-${AUTHENTIK_NEXTCLOUD_CLIENT_SECRET}}"

custom_providers_json="{\"custom_oidc\":[{\"name\":\"authentik\",\"title\":\"Kosmos SSO\",\"authorizeUrl\":\"https://authentik.kosmos.local/application/o/authorize/\",\"tokenUrl\":\"https://authentik.kosmos.local/application/o/token/\",\"userInfoUrl\":\"https://authentik.kosmos.local/application/o/userinfo/\",\"logoutUrl\":\"https://authentik.kosmos.local/application/o/kosmos-nextcloud/end-session/\",\"clientId\":\"${AUTHENTIK_NEXTCLOUD_CLIENT_ID}\",\"clientSecret\":\"${AUTHENTIK_NEXTCLOUD_CLIENT_SECRET_RESOLVED}\",\"scope\":\"openid profile email\",\"groupsClaim\":\"groups\",\"style\":\"openid\",\"defaultGroup\":\"\"}]}"

k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- \
  php occ config:app:set sociallogin custom_providers --value="${custom_providers_json}" >/dev/null

k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- \
  php occ config:app:set sociallogin auto_login --value="custom_oidc/authentik" >/dev/null

k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- \
  php occ config:system:set social_login_auto_redirect --type=bool --value=true >/dev/null

k3s_kubectl -n nextcloud exec deploy/nextcloud-app -- \
  php occ config:app:set sociallogin prevent_create_email_exists --value="1" >/dev/null

echo "Nextcloud Authentik Social Login configured."
