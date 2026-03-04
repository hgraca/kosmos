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

for app_name in richdocuments richdocumentscode; do
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:install "${app_name}" >/dev/null 2>&1 || true
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:enable "${app_name}" >/dev/null 2>&1 || true
done

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:enable files_pdfviewer >/dev/null 2>&1 || true

discovery_url="https://nextcloud.kosmos.local/apps/richdocumentscode/proxy.php?req=/hosting/discovery"
discovery_body="$(mktemp)"
discovery_ready="false"
for ((i=1; i<=30; i++)); do
  discovery_code="$({
    curl --silent --show-error --insecure --connect-timeout 5 --max-time 60 \
      --output "${discovery_body}" --write-out "%{http_code}" "${discovery_url}"
  } || true)"

  if [[ "${discovery_code}" -eq 200 ]] && grep -q 'ext="odt"' "${discovery_body}" && grep -q 'ext="docx"' "${discovery_body}"; then
    discovery_ready="true"
    break
  fi

  sleep 2
done

if [[ "${discovery_ready}" != "true" ]]; then
  echo "Failed to verify built-in CODE discovery endpoint readiness (${discovery_code})." >&2
  rm -f "${discovery_body}"
  exit 1
fi
rm -f "${discovery_body}"

for app_name in richdocuments richdocumentscode files_pdfviewer; do
  verified="false"
  for ((i=1; i<=20; i++)); do
    if docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T app php occ app:list | grep -qE "^  - ${app_name}:"; then
      verified="true"
      break
    fi
    sleep 2
  done

  if [[ "${verified}" != "true" ]]; then
    echo "Failed to verify Nextcloud app '${app_name}' is enabled." >&2
    exit 1
  fi
done

echo "Nextcloud built-in office editing and PDF viewing are configured."
