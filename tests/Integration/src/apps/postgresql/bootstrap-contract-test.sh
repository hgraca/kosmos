#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "POSTGRESQL BOOTSTRAP TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating postgresql bootstrap contract"

BOOTSTRAP="src/apps/postgresql/scripts/bootstrap.sh"
ENV_TEMPLATE=".env.dist"

if [ ! -f "$BOOTSTRAP" ]; then
  fail "Missing bootstrap script: $BOOTSTRAP"
fi

echo "      - checking the database consumers are provisioned"
for consumer in KEYCLOAK FORGEJO NEXTCLOUD; do
  for suffix in DATABASE USERNAME PASSWORD; do
    variable="${consumer}_POSTGRESQL_${suffix}"
    if ! grep -Fq "$variable" "$BOOTSTRAP"; then
      fail "bootstrap.sh does not provision from $variable"
    fi
    if ! grep -Fq "$variable=" "$ENV_TEMPLATE"; then
      fail "$ENV_TEMPLATE is missing $variable"
    fi
  done
done

echo "      - checking the superuser password is required from the environment"
if ! grep -Fq 'POSTGRESQL_PASSWORD=' "$ENV_TEMPLATE"; then
  fail "$ENV_TEMPLATE is missing POSTGRESQL_PASSWORD"
fi

echo "      - checking the script waits for the StatefulSet it depends on"
if ! grep -Fq 'rollout status statefulset/postgresql' "$BOOTSTRAP"; then
  fail "bootstrap.sh must wait for the postgresql StatefulSet before connecting"
fi

echo "      - checking failures abort the apply"
if ! grep -Fq 'ON_ERROR_STOP=1' "$BOOTSTRAP"; then
  fail "bootstrap.sh must run psql with ON_ERROR_STOP=1 so a failed statement aborts"
fi

echo "      - checking identifiers are validated before reaching SQL"
if ! grep -Fq 'sql_identifier' "$BOOTSTRAP"; then
  fail "bootstrap.sh must validate SQL identifiers"
fi

echo "      - checking provisioning is idempotent"
if ! grep -Fq 'IF NOT EXISTS (SELECT FROM pg_roles' "$BOOTSTRAP"; then
  fail "role creation must be guarded by IF NOT EXISTS"
fi
if ! grep -Fq 'WHERE NOT EXISTS (SELECT FROM pg_database' "$BOOTSTRAP"; then
  fail "database creation must be guarded by WHERE NOT EXISTS"
fi

echo "    - postgresql bootstrap contract is valid"
