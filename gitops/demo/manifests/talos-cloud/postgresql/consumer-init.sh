#!/bin/sh
# Sourced by the postgres entrypoint when the data directory is initialised:
# one role and database per consumer, from the postgresql-consumers secret's
# environment. The local pipeline runs the same SQL in its bootstrap step.
#
# A consumer whose three variables are all absent is one this increment has not
# ported yet and is skipped; a consumer with only some of them set is an error,
# never a silent skip.
set -eu

for consumer in KEYCLOAK FORGEJO NEXTCLOUD TALOS_CLOUD_CORE INBUXA; do
    eval "user=\${${consumer}_POSTGRESQL_USERNAME:-}"
    eval "password=\${${consumer}_POSTGRESQL_PASSWORD:-}"
    eval "database=\${${consumer}_POSTGRESQL_DATABASE:-}"
    if [ -z "$user" ] && [ -z "$password" ] && [ -z "$database" ]; then
        continue
    fi
    if [ -z "$user" ] || [ -z "$password" ] || [ -z "$database" ]; then
        echo "consumer ${consumer} is incomplete: username, password and database are all required" >&2
        exit 1
    fi
    case "$user" in
        *[!A-Za-z0-9_]*)
            echo "invalid SQL role: $user" >&2
            exit 1
            ;;
    esac
    case "$database" in
        *[!A-Za-z0-9_-]*)
            echo "invalid SQL database: $database" >&2
            exit 1
            ;;
    esac
    # Doubling the quote is the whole escaping rule for a SQL string literal,
    # as in the local bootstrap step.
    password="$(printf '%s' "$password" | sed "s/'/''/g")"
    # Converges, not just creates: an existing role takes the secret's current
    # password and an existing database its owner, so a rotated credential in
    # the overlay reaches the running database.
    psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${user}') THEN
    CREATE ROLE ${user} LOGIN PASSWORD '${password}';
  ELSE
    ALTER ROLE ${user} WITH LOGIN PASSWORD '${password}';
  END IF;
END
\$\$;
SELECT format('CREATE DATABASE %I OWNER %I', '${database}', '${user}')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${database}')\gexec
ALTER DATABASE "${database}" OWNER TO ${user};
SQL
done
