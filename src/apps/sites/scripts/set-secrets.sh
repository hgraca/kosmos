#!/usr/bin/env bash
# The key that seals a sign-up request on its way to the seeder. It lives in a
# Secret so both pods carry the same one, and it survives an apply.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
COMMON="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
BASE="${TALOS_CLOUD_PROJECT_ROOT:-${COMMON:+$(dirname "$COMMON")}}"
mkdir -p "${BASE:-$ROOT}/storage/sites-sessions"

# Tester sign-ups keep their address in the platform's own database. The
# consumer credentials are required wherever the portal runs.
for var in TALOS_CLOUD_CORE_POSTGRESQL_DATABASE TALOS_CLOUD_CORE_POSTGRESQL_USERNAME TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD || exit 1

stored() {
    local raw decoded
    raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-core-db \
        --ignore-not-found -o jsonpath="{.data.$1}")" || {
        echo "ERROR: could not read sites-core-db" >&2
        return 2
    }
    [ -n "$raw" ] || return 1
    decoded="$(printf '%s' "$raw" | base64 -d 2>/dev/null)" || {
        echo "ERROR: could not decode sites-core-db key $1" >&2
        return 2
    }
    printf '%s' "$decoded"
}

had_secret=0
previous_password=""
previous_database=""
previous_username=""
for key in password database username; do
    value=""
    if value="$(stored "$key")"; then
        had_secret=1
    else
        status=$?
        [ "$status" -eq 1 ] || exit "$status"
        value=""
    fi
    case "$key" in
        password) previous_password="$value" ;;
        database) previous_database="$value" ;;
        username) previous_username="$value" ;;
    esac
done
if [ "$had_secret" -eq 1 ]; then
    for value in "$previous_password" "$previous_database" "$previous_username"; do
        if [ -z "$value" ]; then
            echo "ERROR: sites-core-db is incomplete; refusing to rotate" >&2
            exit 1
        fi
    done
fi

# Rotation: the database app never changes an existing role on its own, so a
# changed credential is applied here before the pod restarts to read the Secret.
db_changed=0
if [ "$had_secret" -eq 1 ] &&
    { [ "$previous_password" != "${TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD}" ] ||
        [ "$previous_database" != "${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE}" ] ||
        [ "$previous_username" != "${TALOS_CLOUD_CORE_POSTGRESQL_USERNAME}" ]; }; then
    db_changed=1
    src/apps/postgresql/scripts/set-role-password.sh \
        "${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE}" "${TALOS_CLOUD_CORE_POSTGRESQL_USERNAME}" "${TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD}" >/dev/null ||
        { echo "ERROR: could not set the password for role ${TALOS_CLOUD_CORE_POSTGRESQL_USERNAME}" >&2; exit 1; }
fi

# smtp4dev is a development inbox, and only where it runs. An empty host leaves
# the transport off: the sign-up is kept, and the confirmation mail is not sent.
# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh
mail_host=""
if smtp4dev_available; then
    mail_host="smtp4dev"
fi

mail_changed=0
mail_secret="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
    --ignore-not-found -o name)" || { echo "ERROR: could not read sites-mail" >&2; exit 1; }
if [ -n "$mail_secret" ]; then
    raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
        -o jsonpath='{.data.host}')" || { echo "ERROR: could not read sites-mail" >&2; exit 1; }
    previous_mail_host="$(printf '%s' "$raw" | base64 -d 2>/dev/null)" ||
        { echo "ERROR: could not decode sites-mail host" >&2; exit 1; }
    if [ "$previous_mail_host" != "$mail_host" ]; then mail_changed=1; fi
fi

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-core-db \
    --from-literal=host="postgresql" \
    --from-literal=database="${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE}" \
    --from-literal=username="${TALOS_CLOUD_CORE_POSTGRESQL_USERNAME}" \
    --from-literal=password="${TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-mail \
    --from-literal=host="${mail_host}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

if { [ "$db_changed" -eq 1 ] || [ "$mail_changed" -eq 1 ]; } &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/sites >/dev/null
fi

echo "Added the Talos Cloud Core database and mail transport secrets"

# The external identity providers a sign-up may use. The portal exchanges a
# sign-up with them and the seeder turns the same JSON into Keycloak identity
# providers for sign-in. Local points every provider at the stub IdP, whose
# client secret is kept across applies so a re-apply does not rotate it.
previous_social="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-social \
    -o jsonpath='{.data.providers}' 2>/dev/null | base64 -d 2>/dev/null || true)"
social_stub_secret=""
if [ "${TALOS_CLOUD_ENV}" = "local" ]; then
    social_stub_secret="$(printf '%s' "${previous_social}" |
        jq -r '.stub.clientSecret // empty' 2>/dev/null || true)"
    [ -n "${social_stub_secret}" ] || social_stub_secret="$(openssl rand -hex 32)"
fi
providers_json="$(TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV}" STUB_SOCIAL_CLIENT_SECRET="${social_stub_secret}" node -e '
    const { renderCatalog } = require("./src/apps/sites/social");
    process.stdout.write(JSON.stringify(renderCatalog(process.env, process.env.STUB_SOCIAL_CLIENT_SECRET || "")));
')"
[ -n "${providers_json}" ] || {
    echo "ERROR: could not render the social identity providers" >&2
    exit 1
}
social_file="$(mktemp)"
social_secret="$(mktemp)"
trap 'rm -f "${social_file}" "${social_secret}"' EXIT
printf '%s' "${providers_json}" > "${social_file}"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-social \
    --from-file=providers="${social_file}" \
    --dry-run=client -o yaml > "${social_secret}"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" apply -f "${social_secret}" >/dev/null
rm -f "${social_file}" "${social_secret}"
if [ "${previous_social}" != "${providers_json}" ] &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/sites >/dev/null
fi
echo "Added the social identity provider configuration"
# Page-view statistics hash visitors with a secret of their own, apart from the
# CMS signing key; generate once and keep it.
usage_secret="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-usage \
    -o jsonpath='{.data.hash-secret}' 2>/dev/null | base64 -d 2>/dev/null || true)"
[ -n "$usage_secret" ] || usage_secret="$(openssl rand -base64 32 | tr -d '\n')"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-usage \
    --from-literal=hash-secret="$usage_secret" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
echo "Added the usage hash secret"

# Sign-up exists only where it is allowed: development, unless a deployment says
# otherwise. Without the key the portal answers 404.
signup_enabled="${SIGNUP_ENABLED:-}"
if [ -z "${signup_enabled}" ]; then
    if [ "${TALOS_CLOUD_ENV}" = "local" ]; then signup_enabled=true; else signup_enabled=false; fi
fi

if [ "${signup_enabled}" != "true" ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete secret signup-key --ignore-not-found=true >/dev/null
    echo "Sign-up is disabled in ${TALOS_CLOUD_ENV}"
    exit 0
fi

key="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret signup-key \
    -o jsonpath='{.data.key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
[ -n "$key" ] || key="$(openssl rand -base64 32 | tr -d '\n')"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic signup-key \
    --from-literal=key="$key" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

echo "Added the sign-up key"
