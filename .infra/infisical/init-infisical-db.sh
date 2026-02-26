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

if [[ -z "${POSTGRES_USER:-}" || -z "${POSTGRES_DB:-}" ]]; then
  echo "POSTGRES_USER/POSTGRES_DB must be set in .env" >&2
  exit 1
fi
if [[ -z "${INFISICAL_DB:-}" || -z "${INFISICAL_DB_USER:-}" || -z "${INFISICAL_DB_PASSWORD:-}" ]]; then
  echo "INFISICAL_DB/INFISICAL_DB_USER/INFISICAL_DB_PASSWORD must be set in .env" >&2
  exit 1
fi

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d db >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T db pg_isready -U "${POSTGRES_USER}" >/dev/null 2>&1; then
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
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T db \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 <<SQL_EOF
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${INFISICAL_DB_USER}') THEN
    CREATE ROLE "${INFISICAL_DB_USER}" LOGIN PASSWORD '${INFISICAL_DB_PASSWORD}';
  END IF;
END\$\$;
SQL_EOF
  STATUS=$?
  if [[ ${STATUS} -ne 0 ]]; then
    set -e
    sleep "${PSQL_SLEEP_SECONDS}"
    continue
  fi

  DB_EXISTS="$(docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T db \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "SELECT 1 FROM pg_database WHERE datname='${INFISICAL_DB}'")"
  STATUS=$?
  if [[ ${STATUS} -ne 0 ]]; then
    set -e
    sleep "${PSQL_SLEEP_SECONDS}"
    continue
  fi

  if [[ "${DB_EXISTS}" != "1" ]]; then
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T db \
      createdb -U "${POSTGRES_USER}" -O "${INFISICAL_DB_USER}" "${INFISICAL_DB}"
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]]; then
      set -e
      sleep "${PSQL_SLEEP_SECONDS}"
      continue
    fi
  fi

  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T db \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 \
    -c "ALTER DATABASE \"${INFISICAL_DB}\" OWNER TO \"${INFISICAL_DB_USER}\";" \
    -c "GRANT ALL PRIVILEGES ON DATABASE \"${INFISICAL_DB}\" TO \"${INFISICAL_DB_USER}\";"
  STATUS=$?
  set -e
  if [[ ${STATUS} -eq 0 ]]; then
    echo "Infisical DB/user ensured."
    break
  fi

  if [[ $i -eq ${PSQL_ATTEMPTS} ]]; then
    echo "Failed to apply Infisical DB init SQL after ${PSQL_ATTEMPTS} attempts" >&2
    exit 1
  fi
  sleep "${PSQL_SLEEP_SECONDS}"
done
