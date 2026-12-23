#!/usr/bin/env bash
# Creates one database + role per consumer, idempotently. The role password is
# never rotated here: an existing role keeps the password it was created with.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-${PLATFORM_NAME:-kosmos}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

# One list: the variables a consumer needs, the template refusal and the
# provisioning all read it, so a new consumer is declared in one place.
consumers=(KEYCLOAK FORGEJO NEXTCLOUD EURO_OFFICE KOSMOS_CORE)

for consumer in "${consumers[@]}"; do
    for suffix in DATABASE USERNAME PASSWORD; do
        var="${consumer}_POSTGRESQL_${suffix}"
        if [ -z "${!var:-}" ]; then
            echo "${var} must be set in .env" >&2
            exit 1
        fi
    done
done

# The bootstrap is where a template placeholder would become a real role's
# password, so it asks the same rule the consumers' own hooks ask.
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
for consumer in "${consumers[@]}"; do
    refuse_template_secret "${consumer}_POSTGRESQL_PASSWORD" || exit 1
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

# Database names may carry a hyphen (`kosmos-core`); %I quotes them in SQL.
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

provision() {
    local database user password
    database="$(sql_database "$1")"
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

for consumer in "${consumers[@]}"; do
    database_var="${consumer}_POSTGRESQL_DATABASE"
    user_var="${consumer}_POSTGRESQL_USERNAME"
    password_var="${consumer}_POSTGRESQL_PASSWORD"
    provision "${!database_var}" "${!user_var}" "${!password_var}"
done
