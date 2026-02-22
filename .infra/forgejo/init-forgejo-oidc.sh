#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"
FORGEJO_CONFIG="/var/lib/gitea/custom/conf/app.ini"
AUTH_SOURCE_NAME="authentik"
DISCOVERY_URL="http://authentik:9000/application/o/kosmos-forgejo/.well-known/openid-configuration"
AUTH_URL="https://authentik.kosmos.local/application/o/authorize/"
TOKEN_URL="https://authentik.kosmos.local/application/o/token/"
PROFILE_URL="https://authentik.kosmos.local/application/o/userinfo/"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

if [[ -z "${AUTHENTIK_FORGEJO_CLIENT_ID:-}" || -z "${AUTHENTIK_FORGEJO_CLIENT_SECRET:-}" ]]; then
  echo "AUTHENTIK_FORGEJO_CLIENT_ID/AUTHENTIK_FORGEJO_CLIENT_SECRET must be set in .env" >&2
  exit 1
fi

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d forgejo >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T forgejo \
      wget --spider -q http://127.0.0.1:3000/ >/dev/null 2>&1; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "Forgejo not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

source_ids="$(
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T forgejo \
    forgejo admin auth list --config "${FORGEJO_CONFIG}" \
  | awk -F'\t' -v target="${AUTH_SOURCE_NAME}" 'NR>1 && $2==target {print $1}'
)"

if [[ -n "${source_ids}" ]]; then
  while IFS= read -r source_id; do
    [[ -z "${source_id}" ]] && continue
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T forgejo \
      forgejo admin auth delete --config "${FORGEJO_CONFIG}" --id "${source_id}" >/dev/null
  done <<< "${source_ids}"
fi

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T forgejo \
  forgejo admin auth add-oauth \
  --config "${FORGEJO_CONFIG}" \
  --name "${AUTH_SOURCE_NAME}" \
  --provider openidConnect \
  --key "${AUTHENTIK_FORGEJO_CLIENT_ID}" \
  --secret "${AUTHENTIK_FORGEJO_CLIENT_SECRET}" \
  --auto-discover-url "${DISCOVERY_URL}" \
  --use-custom-urls true \
  --custom-auth-url "${AUTH_URL}" \
  --custom-token-url "${TOKEN_URL}" \
  --custom-profile-url "${PROFILE_URL}" \
  --scopes openid \
  --scopes profile \
  --scopes email >/dev/null

echo "Forgejo Authentik OIDC source configured."
