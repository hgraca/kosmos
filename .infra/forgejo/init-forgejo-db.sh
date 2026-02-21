#!/usr/bin/env bash
set -euo pipefail

if [ -z "${POSTGRES_USER:-}" ] || [ -z "${POSTGRES_PASSWORD:-}" ]; then
  echo "POSTGRES_USER and POSTGRES_PASSWORD must be set."
  exit 1
fi

if [ -z "${FORGEJO_DB:-}" ] || [ -z "${FORGEJO_DB_USER:-}" ] || [ -z "${FORGEJO_DB_PASSWORD:-}" ]; then
  echo "FORGEJO_DB, FORGEJO_DB_USER, and FORGEJO_DB_PASSWORD must be set."
  exit 1
fi

echo "Ensuring Forgejo database and user exist..."

docker exec \
  -e PGPASSWORD="${POSTGRES_PASSWORD}" \
  db \
  psql -U "${POSTGRES_USER}" -d postgres -v ON_ERROR_STOP=1 \
  -c "DO \$\$ BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${FORGEJO_DB_USER}') THEN
          CREATE ROLE ${FORGEJO_DB_USER} LOGIN PASSWORD '${FORGEJO_DB_PASSWORD}';
        END IF;
      END \$\$;" \
  -c "SELECT 'CREATE DATABASE ${FORGEJO_DB}' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${FORGEJO_DB}')\\gexec" \
  -c "GRANT ALL PRIVILEGES ON DATABASE ${FORGEJO_DB} TO ${FORGEJO_DB_USER};"

echo "Forgejo database bootstrap complete."
