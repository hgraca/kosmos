#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

if [[ -z "${AUTHENTIK_NEXTCLOUD_CLIENT_ID:-}" || -z "${AUTHENTIK_NEXTCLOUD_CLIENT_SECRET:-}" ]]; then
  echo "AUTHENTIK_NEXTCLOUD_CLIENT_ID/AUTHENTIK_NEXTCLOUD_CLIENT_SECRET must be set in .env" >&2
  exit 1
fi

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d app >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  status_json="$(
    curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 "https://kosmos.local/status.php" || true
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

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:install sociallogin >/dev/null 2>&1 || true
docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:enable sociallogin >/dev/null 2>&1 || true

custom_providers_json="$(
  cat <<EOF
{"custom_oidc":[{"name":"authentik","title":"Kosmos SSO","authorizeUrl":"https://authentik.kosmos.local/application/o/authorize/","tokenUrl":"https://authentik.kosmos.local/application/o/token/","userInfoUrl":"https://authentik.kosmos.local/application/o/userinfo/","logoutUrl":"https://authentik.kosmos.local/application/o/kosmos-nextcloud/end-session/","clientId":"${AUTHENTIK_NEXTCLOUD_CLIENT_ID}","clientSecret":"${AUTHENTIK_NEXTCLOUD_CLIENT_SECRET}","scope":"openid profile email","groupsClaim":"groups","style":"openid","defaultGroup":""}]}
EOF
)"

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app \
  php occ config:app:set sociallogin custom_providers --value="${custom_providers_json}" >/dev/null

echo "Nextcloud Authentik Social Login configured."
