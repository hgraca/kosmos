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
# Derived from the template, so a consumer added there is checked here without
# anyone remembering to extend a list.
env_consumers="$(grep -oE '^[A-Z0-9_]+_POSTGRESQL_DATABASE=' "$ENV_TEMPLATE" | sed 's/_POSTGRESQL_DATABASE=//' | sort -u)"
[ -n "$env_consumers" ] || fail "no database consumer is declared in $ENV_TEMPLATE"
consumers_list="$(sed -n 's/^consumers=(\(.*\))$/\1/p' "$BOOTSTRAP")"
[ -n "$consumers_list" ] || fail "bootstrap.sh must declare its consumers in one list"
for consumer in $env_consumers; do
  grep -qw -- "$consumer" <<<"$consumers_list" ||
    fail "bootstrap.sh does not list $consumer as a consumer"
  for suffix in DATABASE USERNAME PASSWORD; do
    variable="${consumer}_POSTGRESQL_${suffix}"
    if ! grep -Fq "$variable=" "$ENV_TEMPLATE"; then
      fail "$ENV_TEMPLATE is missing $variable"
    fi
  done
done
# One loop builds each consumer's three variable names from the list, so a new
# consumer needs nothing but its own entry.
for suffix in DATABASE USERNAME PASSWORD; do
  grep -Fq "POSTGRESQL_${suffix}" "$BOOTSTRAP" ||
    fail "bootstrap.sh must read the ${suffix} variable of every consumer"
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

echo "      - checking an existing role's password is never rotated behind its consumer"
# The bootstrap creates roles; rotation belongs to the consumer that also rolls
# its pod, through the helper beside this script.
if grep -Fq 'ALTER ROLE' "$BOOTSTRAP"; then
  fail "bootstrap must not change an existing role: its consumer would keep the old password"
fi
ROTATE="src/apps/postgresql/scripts/set-role-password.sh"
[ -x "$ROTATE" ] || fail "missing or not executable: $ROTATE"
grep -Fq 'ALTER ROLE ${user} WITH LOGIN PASSWORD' "$ROTATE" ||
  fail "the rotation helper must alter the existing role"
grep -Fq 'ON_ERROR_STOP=1' "$ROTATE" || fail "the rotation helper must fail on an SQL error"
grep -Fq 'sql_identifier' "$ROTATE" || fail "the rotation helper must validate identifiers"

echo "    - postgresql bootstrap contract is valid"
