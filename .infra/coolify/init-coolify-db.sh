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

COOLIFY_DB="${COOLIFY_DB:-coolify}"
COOLIFY_DB_USER="${COOLIFY_DB_USER:-coolify}"
COOLIFY_DB_PASSWORD="${COOLIFY_DB_PASSWORD:-${POSTGRES_PASSWORD:-}}"

if [[ -z "${POSTGRES_USER:-}" || -z "${POSTGRES_DB:-}" ]]; then
  echo "POSTGRES_USER/POSTGRES_DB must be set in .env" >&2
  exit 1
fi
if [[ -z "${COOLIFY_DB_PASSWORD:-}" ]]; then
  echo "COOLIFY_DB_PASSWORD (or POSTGRES_PASSWORD fallback) must be set in .env" >&2
  exit 1
fi

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d postgresql >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T postgresql pg_isready -U "${POSTGRES_USER}" >/dev/null 2>&1; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "Postgres not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

PSQL_ATTEMPTS=20
PSQL_SLEEP_SECONDS=2
for ((i=1; i<=PSQL_ATTEMPTS; i++)); do
  set +e
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T postgresql \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 <<SQL_EOF
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${COOLIFY_DB_USER}') THEN
    CREATE ROLE "${COOLIFY_DB_USER}" LOGIN PASSWORD '${COOLIFY_DB_PASSWORD}';
  END IF;
END\$\$;
SQL_EOF
  STATUS=$?
  if [[ ${STATUS} -ne 0 ]]; then
    set -e
    sleep "${PSQL_SLEEP_SECONDS}"
    continue
  fi

  DB_EXISTS="$(docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T postgresql \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "SELECT 1 FROM pg_database WHERE datname='${COOLIFY_DB}'")"
  STATUS=$?
  if [[ ${STATUS} -ne 0 ]]; then
    set -e
    sleep "${PSQL_SLEEP_SECONDS}"
    continue
  fi

  if [[ "${DB_EXISTS}" != "1" ]]; then
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T postgresql \
      createdb -U "${POSTGRES_USER}" -O "${COOLIFY_DB_USER}" "${COOLIFY_DB}"
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]]; then
      set -e
      sleep "${PSQL_SLEEP_SECONDS}"
      continue
    fi
  fi

  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T postgresql \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 \
    -c "ALTER DATABASE \"${COOLIFY_DB}\" OWNER TO \"${COOLIFY_DB_USER}\";" \
    -c "GRANT ALL PRIVILEGES ON DATABASE \"${COOLIFY_DB}\" TO \"${COOLIFY_DB_USER}\";"
  STATUS=$?
  set -e
  if [[ ${STATUS} -eq 0 ]]; then
    echo "Coolify DB/user ensured."
    break
  fi

  if [[ $i -eq ${PSQL_ATTEMPTS} ]]; then
    echo "Failed to apply Coolify DB init SQL after ${PSQL_ATTEMPTS} attempts" >&2
    exit 1
  fi
  sleep "${PSQL_SLEEP_SECONDS}"
done
