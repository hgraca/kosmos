#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"
BLUEPRINT_PATH="/blueprints/custom/kosmos-sso-blueprint.yaml"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

required_vars=(
  KOSMOS_SSO_USER
  KOSMOS_SSO_EMAIL
  KOSMOS_SSO_PASSWORD
  AUTHENTIK_FORGEJO_CLIENT_ID
  AUTHENTIK_FORGEJO_CLIENT_SECRET
  AUTHENTIK_NEXTCLOUD_CLIENT_ID
  AUTHENTIK_NEXTCLOUD_CLIENT_SECRET
)

for var_name in "${required_vars[@]}"; do
  if [[ -z "${!var_name:-}" ]]; then
    echo "${var_name} must be set in .env" >&2
    exit 1
  fi
done

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d authentik >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T authentik \
      python -c 'import urllib.request; urllib.request.urlopen("http://127.0.0.1:9000/")' >/dev/null 2>&1; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "Authentik not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T authentik \
  ak apply_blueprint "${BLUEPRINT_PATH}" >/dev/null

echo "Authentik SSO blueprint applied."
