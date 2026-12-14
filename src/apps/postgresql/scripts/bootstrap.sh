#!/usr/bin/env bash
# Creates one database + role per consumer, idempotently. The role password is
# never rotated here: an existing role keeps the password it was created with.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

for var in KEYCLOAK_POSTGRESQL_DATABASE KEYCLOAK_POSTGRESQL_USERNAME KEYCLOAK_POSTGRESQL_PASSWORD \
    FORGEJO_POSTGRESQL_DATABASE FORGEJO_POSTGRESQL_USERNAME FORGEJO_POSTGRESQL_PASSWORD \
    NEXTCLOUD_POSTGRESQL_DATABASE NEXTCLOUD_POSTGRESQL_USERNAME NEXTCLOUD_POSTGRESQL_PASSWORD \
    EURO_OFFICE_POSTGRESQL_DATABASE EURO_OFFICE_POSTGRESQL_USERNAME EURO_OFFICE_POSTGRESQL_PASSWORD; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# The StatefulSet is applied in the same pass, so it may not exist yet.
for _ in $(seq 1 60); do
    if "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get statefulset postgresql >/dev/null 2>&1; then
        break
    fi
    sleep 2
done
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status statefulset/postgresql --timeout=180s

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

# Doubling the quote is the whole escaping rule for a SQL string literal.
sql_literal() {
    printf "%s" "$1" | sed "s/'/''/g"
}

provision() {
    local database user password
    database="$(sql_identifier "$1")"
    user="$(sql_identifier "$2")"
    password="$(sql_literal "$3")"

    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i statefulset/postgresql -- \
        psql -U postgres -d postgres -v ON_ERROR_STOP=1 <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${user}') THEN
    CREATE ROLE ${user} LOGIN PASSWORD '${password}';
  END IF;
END
\$\$;
SELECT format('CREATE DATABASE %I OWNER %I', '${database}', '${user}')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${database}')\gexec
SQL
    echo "Provisioned database ${database} for role ${user}"
}

provision "${KEYCLOAK_POSTGRESQL_DATABASE}" "${KEYCLOAK_POSTGRESQL_USERNAME}" "${KEYCLOAK_POSTGRESQL_PASSWORD}"
provision "${FORGEJO_POSTGRESQL_DATABASE}" "${FORGEJO_POSTGRESQL_USERNAME}" "${FORGEJO_POSTGRESQL_PASSWORD}"
provision "${NEXTCLOUD_POSTGRESQL_DATABASE}" "${NEXTCLOUD_POSTGRESQL_USERNAME}" "${NEXTCLOUD_POSTGRESQL_PASSWORD}"
provision "${EURO_OFFICE_POSTGRESQL_DATABASE}" "${EURO_OFFICE_POSTGRESQL_USERNAME}" "${EURO_OFFICE_POSTGRESQL_PASSWORD}"
