#!/usr/bin/env bash
# The two secrets the document server needs: the JWT it shares with the drive,
# and its own database credentials.
#
# The JWT is generated once and then kept. Regenerating it on every apply would
# leave the drive and the editors disagreeing until both restarted, and the
# failure looks like a connection error, not like a secret.
#
# Rotation therefore spans both apps: this script restarts the deployment, and the
# drive takes the new value on its own seed. Locally, render the overlay's SOPS
# secret with src/scripts/local-secrets.sh; remote operators use their own key
# with src/scripts/demo-sops.sh.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Euro-Office secrets: $*" >&2
    exit 1
}

for var in EURO_OFFICE_POSTGRESQL_DATABASE EURO_OFFICE_POSTGRESQL_USERNAME EURO_OFFICE_POSTGRESQL_PASSWORD; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# The postgresql app provisions the role from the same .env value, so the
# password is never rewritten here: two spellings would not authenticate.
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret EURO_OFFICE_POSTGRESQL_PASSWORD || exit 1

# Returns 0 with the stored value of one key, or 1 when it is not there. An API
# error is neither: generating a new secret over one would diverge the two sides.
stored() {
    local raw
    raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret euro-office-credentials \
        --ignore-not-found -o jsonpath="{.data.$1}")" || {
        echo "ERROR: could not read euro-office-credentials" >&2
        return 2
    }
    [ -n "$raw" ] || return 1
    printf '%s' "$raw" | base64 -d
}

had_secret=0
previous_jwt=""
previous_db_name=""
previous_db_user=""
previous_db_password=""
for key in jwt-secret db-name db-user db-password; do
    value=""
    if value="$(stored "$key")"; then
        had_secret=1
    else
        status=$?
        [ "$status" -eq 1 ] || exit "$status"
        value=""
    fi
    case "$key" in
        jwt-secret) previous_jwt="$value" ;;
        db-name) previous_db_name="$value" ;;
        db-user) previous_db_user="$value" ;;
        db-password) previous_db_password="$value" ;;
    esac
done

jwt_secret="${EURO_OFFICE_JWT_SECRET:-}"
case "$jwt_secret" in
    "" | CHANGE_ME_*)
        # The template's value is not a secret. Take the one an earlier apply
        # generated, so the two sides keep agreeing across applies.
        jwt_secret="$previous_jwt"
        ;;
esac
[ -n "$jwt_secret" ] || jwt_secret="$(openssl rand -hex 32)"

# HS256 refuses a key shorter than 32 characters, and the connector reports that
# as a failed connection long after the apply looked successful.
if [ "${#jwt_secret}" -lt 32 ]; then
    echo "ERROR: the JWT secret must be at least 32 characters" >&2
    exit 1
fi

# Rotation: the role moves with the Secret. The database app never changes an
# existing role on its own, so a changed credential has to be applied here,
# before the pod is restarted to read the new one.
db_changed=0
if [ "$had_secret" -eq 1 ] &&
    { [ "$previous_db_password" != "${EURO_OFFICE_POSTGRESQL_PASSWORD}" ] ||
        [ "$previous_db_name" != "${EURO_OFFICE_POSTGRESQL_DATABASE}" ] ||
        [ "$previous_db_user" != "${EURO_OFFICE_POSTGRESQL_USERNAME}" ]; }; then
    db_changed=1
    src/apps/postgresql/scripts/set-role-password.sh \
        "${EURO_OFFICE_POSTGRESQL_DATABASE}" "${EURO_OFFICE_POSTGRESQL_USERNAME}" "${EURO_OFFICE_POSTGRESQL_PASSWORD}" >/dev/null ||
        fail "could not set the password for role ${EURO_OFFICE_POSTGRESQL_USERNAME}"
fi

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic euro-office-credentials \
    --from-literal=jwt-secret="${jwt_secret}" \
    --from-literal=db-name="${EURO_OFFICE_POSTGRESQL_DATABASE}" \
    --from-literal=db-user="${EURO_OFFICE_POSTGRESQL_USERNAME}" \
    --from-literal=db-password="${EURO_OFFICE_POSTGRESQL_PASSWORD}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

# A changed Secret reaches the container only through a new pod: every value here
# is an environment variable fixed at container start.
if [ "$had_secret" -eq 1 ] &&
    { [ "$previous_jwt" != "$jwt_secret" ] || [ "$db_changed" -eq 1 ]; } &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment euro-office >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/euro-office >/dev/null
fi

echo "Added the Euro-Office credentials and JWT secret"
