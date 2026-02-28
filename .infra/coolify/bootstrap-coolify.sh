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
if [[ -f "${RUNTIME_ENV_FILE}" ]]; then
  # shellcheck disable=SC1090
  set -a
  source "${RUNTIME_ENV_FILE}"
  set +a
fi

docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" up -d coolify >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2

for ((i=1; i<=ATTEMPTS; i++)); do
  if docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" exec -T coolify php artisan --version >/dev/null 2>&1; then
    break
  fi

  sleep "${SLEEP_SECONDS}"
  if [[ ${i} -eq ${ATTEMPTS} ]]; then
    echo "Coolify was not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" exec -T coolify \
  php artisan tinker --execute='if (\App\Models\User::count() === 0) { \App\Models\User::create(["name" => env("ROOT_USERNAME", "admin"), "email" => env("ROOT_USER_EMAIL", "admin@kosmos.local"), "password" => \Illuminate\Support\Facades\Hash::make(env("ROOT_USER_PASSWORD", "CoolifyAdmin1!")), "email_verified_at" => now()]); } echo \App\Models\User::count();' >/dev/null

user_count="$(docker compose --env-file "${ENV_FILE}" --env-file "${RUNTIME_ENV_FILE}" -f "${COMPOSE_FILE}" exec -T coolify php artisan tinker --execute='echo \App\Models\User::count();' | tail -n 1 | tr -d '\r')"
if [[ -z "${user_count}" || "${user_count}" -lt 1 ]]; then
  echo "Coolify root bootstrap failed; no user found in database" >&2
  exit 1
fi

echo "Coolify root bootstrap ensured (${user_count} user(s) present)."
