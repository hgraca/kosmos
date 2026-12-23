#!/usr/bin/env bash
# Sets one role's password to the value a consumer passes in, creating the role
# and its database if they are not there yet.
#
# The bootstrap creates roles and deliberately leaves an existing one's password
# alone. A consumer that has to rotate its own password calls this right after
# writing its Secret and before rolling its pod, so the role and the credential
# the pod reads move together instead of one running ahead of the other.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

if [ "$#" -ne 3 ]; then
    echo "usage: $0 <database> <user> <password>" >&2
    exit 1
fi
database="$1"
user="$2"
password="$3"

# Identifiers are interpolated into SQL, so they are restricted to plain names.
sql_identifier() {
    case "$1" in
        '' | *[!A-Za-z0-9_]*)
            echo "invalid SQL identifier: '$1'" >&2
            exit 1
            ;;
    esac
    printf '%s' "$1"
}

# Database names may carry a hyphen (`talos-cloud-core`); they are quoted below.
sql_database() {
    case "$1" in
        '' | *[!A-Za-z0-9_-]*)
            echo "invalid SQL identifier: '$1'" >&2
            exit 1
            ;;
    esac
    printf '%s' "$1"
}

# Doubling the quote is the whole escaping rule for a SQL string literal.
sql_literal() {
    printf "%s" "$1" | sed "s/'/''/g"
}

database="$(sql_database "$database")"
user="$(sql_identifier "$user")"

# The guard lives here too, not only in the consumer that calls this: the helper
# is an executable entry point of its own, and a placeholder must not reach a
# role through it either.
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_value "the password for role ${user}" "$password" || exit 1

password="$(sql_literal "$password")"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
    psql -U postgres -d postgres -v ON_ERROR_STOP=1 <<SQL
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
-- A database that already existed keeps its old owner, and the new role cannot
-- create its schema in a database it does not own.
ALTER DATABASE "${database}" OWNER TO ${user};
SQL

echo "Set the password for role ${user}"
