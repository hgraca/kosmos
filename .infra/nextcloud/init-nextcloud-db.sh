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

RUNTIME_ENV_FILE="${STORAGE_PATH}/openbao/compose.runtime.env"
if [[ -f "${RUNTIME_ENV_FILE}" ]]; then
  set -a
  source "${RUNTIME_ENV_FILE}"
  set +a
fi

if [[ -z "${POSTGRES_USER:-}" || -z "${POSTGRES_DB:-}" ]]; then
  echo "POSTGRES_USER/POSTGRES_DB must be set in .env" >&2
  exit 1
fi
if [[ -z "${NEXTCLOUD_DB:-}" || -z "${NEXTCLOUD_DB_USER:-}" ]]; then
  echo "NEXTCLOUD_DB/NEXTCLOUD_DB_USER must be set in .env" >&2
  exit 1
fi

nextcloud_db_password="${KOSMOS_SECRET_NEXTCLOUD_DB_PASSWORD:-${NEXTCLOUD_DB_PASSWORD:-}}"
if [[ -z "${nextcloud_db_password}" ]]; then
  echo "ERROR: NEXTCLOUD_DB_PASSWORD must be set in .env/runtime env" >&2
  exit 1
fi

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"
KUBECTL="docker run --rm --network host --add-host localhost2:127.0.0.1 -v ${KUBECONFIG_PATH}:/kubeconfig:ro ${K3D_IMAGE} kubectl --kubeconfig /kubeconfig"

ATTEMPTS=30
for ((i=1; i<=ATTEMPTS; i++)); do
  PG_POD="$(${KUBECTL} get pod -n postgresql -l app=postgresql -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [[ -n "${PG_POD}" ]] && ${KUBECTL} exec -n postgresql "${PG_POD}" -- pg_isready -U "${POSTGRES_USER}" >/dev/null 2>&1; then
    break
  fi
  sleep 2
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "ERROR: PostgreSQL pod not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

PSQL_ATTEMPTS=20
for ((i=1; i<=PSQL_ATTEMPTS; i++)); do
  set +e
  ${KUBECTL} exec -n postgresql "${PG_POD}" -- \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 \
    -c "DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${NEXTCLOUD_DB_USER}') THEN CREATE ROLE \"${NEXTCLOUD_DB_USER}\" LOGIN PASSWORD '${nextcloud_db_password}'; END IF; END\$\$;"
  STATUS=$?
  if [[ ${STATUS} -ne 0 ]]; then
    set -e; sleep 2; continue
  fi

  DB_EXISTS="$(${KUBECTL} exec -n postgresql "${PG_POD}" -- \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "SELECT 1 FROM pg_database WHERE datname='${NEXTCLOUD_DB}'")"
  STATUS=$?
  if [[ ${STATUS} -ne 0 ]]; then
    set -e; sleep 2; continue
  fi

  if [[ "${DB_EXISTS}" != "1" ]]; then
    ${KUBECTL} exec -n postgresql "${PG_POD}" -- \
      createdb -U "${POSTGRES_USER}" -O "${NEXTCLOUD_DB_USER}" "${NEXTCLOUD_DB}"
    STATUS=$?
    if [[ ${STATUS} -ne 0 ]]; then
      set -e; sleep 2; continue
    fi
  fi

  ${KUBECTL} exec -n postgresql "${PG_POD}" -- \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 \
    -c "ALTER DATABASE \"${NEXTCLOUD_DB}\" OWNER TO \"${NEXTCLOUD_DB_USER}\";" \
    -c "GRANT ALL PRIVILEGES ON DATABASE \"${NEXTCLOUD_DB}\" TO \"${NEXTCLOUD_DB_USER}\";"
  STATUS=$?
  set -e
  if [[ ${STATUS} -eq 0 ]]; then
    echo "Nextcloud DB/user ensured."
    break
  fi

  if [[ $i -eq ${PSQL_ATTEMPTS} ]]; then
    echo "ERROR: Failed to apply Nextcloud DB init SQL after ${PSQL_ATTEMPTS} attempts" >&2
    exit 1
  fi
  sleep 2
done
