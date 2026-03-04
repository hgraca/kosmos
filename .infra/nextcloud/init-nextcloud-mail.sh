#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d app >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  status_json="$(
    curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 "https://nextcloud.kosmos.local/status.php" || true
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

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:install mail >/dev/null 2>&1 || true
docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:enable mail >/dev/null 2>&1 || true

for ((i=1; i<=ATTEMPTS; i++)); do
  if docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:list | grep -qE '^  - mail:'; then
    echo "Nextcloud Mail app is installed and enabled."
    exit 0
  fi
  sleep "${SLEEP_SECONDS}"
done

echo "Failed to verify that Nextcloud Mail app is enabled." >&2
exit 1
