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

RUNTIME_ENV_FILE="${STORAGE_PATH}/openbao/compose.runtime.env"
PATCH_FILE="${ROOT_DIR}/.infra/coolify/patches/0001-trusted-header-autologin.patch"

if [[ ! -f "${PATCH_FILE}" ]]; then
  echo "Missing patch file at ${PATCH_FILE}" >&2
  exit 1
fi

docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" up -d coolify >/dev/null

container_id="$(docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" ps -q coolify)"
if [[ -z "${container_id}" ]]; then
  echo "Could not resolve Coolify container id" >&2
  exit 1
fi

docker cp "${PATCH_FILE}" "${container_id}:/tmp/coolify-trusted-header.patch"

docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" exec -T coolify \
  sh -lc 'cd /var/www/html && if git apply --reverse --check /tmp/coolify-trusted-header.patch >/dev/null 2>&1; then echo "Coolify patch already applied."; else git apply --check /tmp/coolify-trusted-header.patch && git apply /tmp/coolify-trusted-header.patch && echo "Coolify patch applied."; fi'

docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" restart coolify >/dev/null
