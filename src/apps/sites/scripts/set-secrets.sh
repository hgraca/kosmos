#!/usr/bin/env bash
# The key that seals a sign-up request on its way to the seeder. It lives in a
# Secret so both pods carry the same one, and it survives an apply.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
COMMON="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
BASE="${TALOS_CLOUD_PROJECT_ROOT:-${COMMON:+$(dirname "$COMMON")}}"
mkdir -p "${BASE:-$ROOT}/storage/sites-sessions" "${BASE:-$ROOT}/storage/sites-storage-state"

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

# smtp4dev is a development inbox, and only where it runs. Staging and prod
# submit through Inbuxa as the no-reply sender: there the seeder owns
# sites-mail and delivers the dynamic app password, so this hook leaves it
# alone. An empty host leaves the transport off: the sign-up is kept, and the
# confirmation mail is not sent.
# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh
mail_owned_by_seeder=no
mail_host=""
mail_port="1025"
mail_secure="false"
mail_user=""
mail_password=""
if inbuxa_available; then
    mail_owned_by_seeder=yes
elif smtp4dev_available; then
    mail_host="smtp4dev"
fi

mail_changed=0
if [ "${mail_owned_by_seeder}" = no ]; then
    mail_secret="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
        --ignore-not-found -o name)" || { echo "ERROR: could not read sites-mail" >&2; exit 1; }
    join_mail_values() {
        local out="" first=1 value
        for value in "$@"; do
            if [ "$first" -eq 1 ]; then out="$value"; first=0; else out="${out}"$'\n'"$value"; fi
        done
        printf '%s' "$out"
    }
    if [ -n "$mail_secret" ]; then
        previous_mail_host="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
            -o jsonpath='{.data.host}' | base64 -d 2>/dev/null)" ||
            { echo "ERROR: could not read sites-mail host" >&2; exit 1; }
        previous_mail_port="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
            -o jsonpath='{.data.port}' | base64 -d 2>/dev/null || true)"
        previous_mail_secure="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
            -o jsonpath='{.data.secure}' | base64 -d 2>/dev/null || true)"
        previous_mail_user="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
            -o jsonpath='{.data.user}' | base64 -d 2>/dev/null || true)"
        previous_mail_password="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-mail \
            -o jsonpath='{.data.password}' | base64 -d 2>/dev/null || true)"
        previous_mail="$(join_mail_values "${previous_mail_host}" "${previous_mail_port}" "${previous_mail_secure}" \
            "${previous_mail_user}" "${previous_mail_password}")"
        now_mail="$(join_mail_values "${mail_host}" "${mail_port}" "${mail_secure}" "${mail_user}" "${mail_password}")"
        if [ "${previous_mail}" != "${now_mail}" ]; then mail_changed=1; fi
    fi
fi

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-core-db \
    --from-literal=host="postgresql" \
    --from-literal=database="${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE}" \
    --from-literal=username="${TALOS_CLOUD_CORE_POSTGRESQL_USERNAME}" \
    --from-literal=password="${TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

if [ "${mail_owned_by_seeder}" = no ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-mail \
        --from-literal=host="${mail_host}" \
        --from-literal=port="${mail_port}" \
        --from-literal=secure="${mail_secure}" \
        --from-literal=user="${mail_user}" \
        --from-literal=password="${mail_password}" \
        --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
fi

if { [ "$db_changed" -eq 1 ] || [ "$mail_changed" -eq 1 ]; } &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/sites >/dev/null
fi
# The importer reads sites-mail as env vars too; a transport change rolls it.
if [ "$mail_changed" -eq 1 ] &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites-importer >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/sites-importer >/dev/null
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

# The cloud-import service: the key sealing a provider token on the volume, the
# provider clients (the same read-only registrations social sign-up uses), and
# the IMAP destination — the development inbox where it runs, empty elsewhere.
import_key="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import \
    -o jsonpath='{.data.key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
[ -n "$import_key" ] || import_key="$(openssl rand -base64 32 | tr -d '\n')"
import_capability_key="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import \
    -o jsonpath='{.data.capability-key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
[ -n "$import_capability_key" ] || import_capability_key="$(openssl rand -base64 32 | tr -d '\n')"
import_clients="$(node -e '
    const { clientsFromEnv } = require("./src/apps/sites/import");
    process.stdout.write(JSON.stringify(clientsFromEnv(process.env)));
')"
[ -n "${import_clients}" ] || import_clients="{}"
imap_host="${IMPORT_IMAP_HOST:-}"
imap_shared="false"
if [ -z "${imap_host}" ] && smtp4dev_available; then imap_host="smtp4dev"; fi
# A shared/one-inbox login is the dev inbox alone: another server gets the
# per-member guard even when smtp4dev happens to be deployed beside it.
if [ "${imap_host}" = "smtp4dev" ] && smtp4dev_available; then imap_shared="true"; fi
imap_port="${IMPORT_IMAP_PORT:-1143}"
imap_secure="${IMPORT_IMAP_SECURE:-}"
if [ -z "${imap_secure}" ]; then
    # A real server defaults to TLS (implicit, port 993); only the dev inbox
    # may run plaintext.
    if [ "${imap_host}" = "smtp4dev" ] && smtp4dev_available; then
        imap_secure="false"
    else
        imap_secure="true"
    fi
fi
if [ "${imap_secure}" != "true" ] && [ "${imap_host}" != "smtp4dev" ]; then
    echo "ERROR: IMPORT_IMAP_SECURE=false is only allowed for the smtp4dev inbox" >&2
    exit 1
fi
imap_user="${IMPORT_IMAP_USER:-}"
imap_password="${IMPORT_IMAP_PASSWORD:-}"
# Read every previous value decoded, and compare the same representation the
# new values are built from: an unchanged secret must not restart a job.
previous_import="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import \
    -o jsonpath='{.data.clients}' 2>/dev/null | base64 -d 2>/dev/null || true)"
previous_import_capability="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import \
    -o jsonpath='{.data.capability-key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
join_import_values() {
    local out="" first=1 value
    for value in "$@"; do
        if [ "$first" -eq 1 ]; then out="$value"; first=0; else out="${out}"$'\n'"$value"; fi
    done
    printf '%s' "$out"
}
previous_import_imap="$(join_import_values \
    "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import -o jsonpath='{.data.imap-host}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
    "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import -o jsonpath='{.data.imap-port}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
    "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import -o jsonpath='{.data.imap-secure}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
    "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import -o jsonpath='{.data.imap-user}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
    "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import -o jsonpath='{.data.imap-password}' 2>/dev/null | base64 -d 2>/dev/null || true)" \
    "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-import -o jsonpath='{.data.imap-shared}' 2>/dev/null | base64 -d 2>/dev/null || true)")"
now_import_imap="$(join_import_values "${imap_host}" "${imap_port}" "${imap_secure}" "${imap_user}" "${imap_password}" "${imap_shared}")"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-import \
    --from-literal=key="${import_key}" \
    --from-literal=capability-key="${import_capability_key}" \
    --from-literal=clients="${import_clients}" \
    --from-literal=imap-host="${imap_host}" \
    --from-literal=imap-port="${imap_port}" \
    --from-literal=imap-secure="${imap_secure}" \
    --from-literal=imap-user="${imap_user}" \
    --from-literal=imap-password="${imap_password}" \
    --from-literal=imap-shared="${imap_shared}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
if [ "${previous_import}" != "${import_clients}" ] &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/sites >/dev/null
fi
# The importer is only restarted when the secret changed: an unconditional
# restart would kill an in-flight import on every apply.
if [ "${previous_import}" != "${import_clients}" ] || [ "${previous_import_imap}" != "${now_import_imap}" ]; then
    if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites-importer >/dev/null 2>&1; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/sites-importer >/dev/null
    fi
fi
if [ "${previous_import_capability}" != "${import_capability_key}" ]; then
    # Both the portal (which signs the capability) and the storage service
    # (which verifies it) read the key at boot; a changed key must roll both,
    # or the portal signs with the old value while storage checks the new one.
    for capability_workload in sites sites-storage; do
        if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "${capability_workload}" >/dev/null 2>&1; then
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart "deployment/${capability_workload}" >/dev/null
        fi
    done
fi
echo "Added the cloud-import secret"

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
