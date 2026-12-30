#!/usr/bin/env bash
# Writes every SOPS-encrypted Secret the local GitOps tree (gitops/local)
# references, from `.env` and the platform's local values.
#
# Local is one developer's cluster and its credentials are disposable, but the
# pipeline is the remote environments': SOPS files encrypted to this
# environment's age key, decrypted by KSOPS in the Argo CD repo-server. Values
# this script generates (the Talk/Whiteboard/Euro-Office JWTs, the sites hash
# keys, the stub social secret) are kept across runs by decrypting the existing
# file with the operator's key, so re-running never rotates a live credential.
#
# Usage: src/scripts/local-secrets.sh
# Needs `sops` and the age private key named by TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE.
set -euo pipefail

export TALOS_CLOUD_ENV=local
export PLATFORM_DOMAIN="$(bash src/scripts/env-domain.sh local "${PLATFORM_NAME:-talos-cloud}")"
# shellcheck source=src/scripts/load-env.sh
. src/scripts/load-env.sh .

ROOT="gitops/local/manifests"
THEME="talos-cloud"
ADMIN_USER="${TRAEFIK_DASHBOARD_USER:-admin}"

fail() {
    echo "local-secrets: $*" >&2
    exit 1
}

cleanup_files=()
cleanup() { rm -f "${cleanup_files[@]}"; }
trap cleanup EXIT

command -v sops >/dev/null 2>&1 || fail "sops is required on PATH"
command -v jq >/dev/null 2>&1 || fail "jq is required on PATH"
command -v yq >/dev/null 2>&1 || fail "yq is required on PATH"
command -v node >/dev/null 2>&1 || fail "node is required on PATH (renders the sites provider catalogs)"
age_key="${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}"
[ -n "$age_key" ] || fail "TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE must be set in .env"
[ -r "$age_key" ] || fail "cannot read the local age key: $age_key"
export SOPS_AGE_KEY_FILE="$age_key"

# A value the template left as a placeholder is not a secret: development runs
# on guessable credentials, so the local rule replaces it with the username (or
# the fixed development fallback) rather than publishing CHANGE_ME_*.
local_value() { # <value> <fallback>
    local value="$1" fallback="$2"
    case "$value" in
        "" | CHANGE_ME_*) printf '%s' "$fallback" ;;
        *) printf '%s' "$value" ;;
    esac
}

existing_value() { # <file> <yq-path>
    local file="$1" path="$2" decrypted value
    # Absence is the only case that means "nothing generated yet"; a decrypt or
    # parse failure must fail, never read as absent and rotate a live secret.
    [ -f "$file" ] || return 0
    decrypted="$(sops -d "$file")" ||
        fail "cannot decrypt $file — check TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE and the .sops.yaml recipient (see gitops/local/README.md)"
    value="$(printf '%s' "$decrypted" | yq -r "$path // \"\"")" ||
        fail "cannot read $path from $file"
    printf '%s' "$value"
}

# Writes one Secret as a SOPS file. Callers pass KEY=VALUE pairs; multi-line
# values become YAML literal blocks. The whole document is built first, then
# encrypted to the environment's rule in .sops.yaml.
write_secret() { # <dir> <name> <namespace> <key=value>...
    local dir="$1" name="$2" namespace="$3"
    shift 3
    local out="$dir/$name.sops.yaml" tmp plain
    mkdir -p "$dir"
    plain="$(mktemp "${TMPDIR:-/tmp}/local-secret.XXXXXX.yaml")"
    tmp="$(mktemp "${TMPDIR:-/tmp}/local-secret-sops.XXXXXX.yaml")"
    cleanup_files+=("$plain" "$tmp")
    {
        printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n' "$name" "$namespace"
        for pair in "$@"; do
            local key="${pair%%=*}" value="${pair#*=}"
            case "$value" in
                *$'\n'*)
                    printf '  %s: |\n' "$key"
                    printf '%s\n' "$value" | sed 's/^/    /'
                    ;;
                *)
                    printf "  %s: '%s'\n" "$key" "${value//\'/\'\'}"
                    ;;
            esac
        done
    } > "$plain"
    sops --encrypt --filename-override "$out" --input-type yaml --output-type yaml "$plain" > "$tmp"
    mv "$tmp" "$out"
    rm -f "$plain"
    printf 'encrypted %s\n' "$out"
}

random_hex() {
    openssl rand -hex 32
}

# ---------------------------------------------------------------------------
# PostgreSQL: the superuser and one credential set per consumer active locally.
# ---------------------------------------------------------------------------
write_secret "$ROOT/talos-cloud/postgresql" postgresql-credentials "$TALOS_CLOUD_NAMESPACE" \
    "user=postgres" \
    "password=${POSTGRESQL_PASSWORD}"

consumers=(KEYCLOAK FORGEJO NEXTCLOUD EURO_OFFICE TALOS_CLOUD_CORE)
consumer_pairs=()
for consumer in "${consumers[@]}"; do
    database_var="${consumer}_POSTGRESQL_DATABASE"
    username_var="${consumer}_POSTGRESQL_USERNAME"
    password_var="${consumer}_POSTGRESQL_PASSWORD"
    case "$consumer" in
        KEYCLOAK) database_default=keycloak username_default=keycloak ;;
        FORGEJO) database_default=forgejo username_default=forgejo ;;
        NEXTCLOUD) database_default=nextcloud username_default=nextcloud ;;
        EURO_OFFICE) database_default=eurooffice username_default=eurooffice ;;
        TALOS_CLOUD_CORE) database_default=talos-cloud-core username_default=talos_cloud_core ;;
    esac
    consumer_pairs+=(
        "${database_var}=${!database_var:-$database_default}"
        "${username_var}=${!username_var:-$username_default}"
        "${password_var}=${!password_var:-CHANGE_ME_${password_var}}"
    )
done
write_secret "$ROOT/talos-cloud/postgresql" postgresql-consumers "$TALOS_CLOUD_NAMESPACE" \
    "${consumer_pairs[@]}"

# ---------------------------------------------------------------------------
# Valkey: the ACL file (admin + the consumers with a password configured) plus
# the admin and Nextcloud credential secrets.
# ---------------------------------------------------------------------------
acl_content=$'user default off\n'
acl_content+="user admin on >${VALKEY_ADMIN_PASSWORD} ~* &* +@all"$'\n'
for app in nextcloud; do
    app_upper="${app^^}"
    pass_var="${app_upper}_VALKEY_PASSWORD"
    prefix_var="${app_upper}_VALKEY_PREFIX"
    username_var="${app_upper}_VALKEY_USERNAME"
    patterns_var="${app_upper}_VALKEY_KEY_PATTERNS"
    password="${!pass_var:-}"
    [ -n "$password" ] || continue
    username="${!username_var:-$app}"
    prefix="${!prefix_var:-$app:}"
    patterns="~${prefix}*"
    for pattern in ${!patterns_var:-}; do
        patterns+=" ~${pattern}"
    done
    acl_content+="user $username on >$password $patterns &* +@all -@admin -@dangerous -flushall -flushdb -swapdb"$'\n'
done
write_secret "$ROOT/talos-cloud/valkey" valkey-acl "$TALOS_CLOUD_NAMESPACE" \
    "users.acl=${acl_content%$'\n'}"
write_secret "$ROOT/talos-cloud/valkey" valkey-admin-credentials "$TALOS_CLOUD_NAMESPACE" \
    "username=admin" \
    "password=${VALKEY_ADMIN_PASSWORD}"
write_secret "$ROOT/talos-cloud/valkey" nextcloud-valkey-credentials "$TALOS_CLOUD_NAMESPACE" \
    "host=valkey" \
    "port=6379" \
    "username=${NEXTCLOUD_VALKEY_USERNAME:-nextcloud}" \
    "password=${NEXTCLOUD_VALKEY_PASSWORD}" \
    "database=${NEXTCLOUD_VALKEY_DATABASE:-0}" \
    "prefix=${NEXTCLOUD_VALKEY_PREFIX:-nextcloud}"

# ---------------------------------------------------------------------------
# Keycloak: its database role and the bootstrap master administrator.
# ---------------------------------------------------------------------------
write_secret "$ROOT/talos-cloud/keycloak" keycloak-db-credentials "$TALOS_CLOUD_NAMESPACE" \
    "username=${KEYCLOAK_POSTGRESQL_USERNAME}" \
    "password=${KEYCLOAK_POSTGRESQL_PASSWORD}"
write_secret "$ROOT/talos-cloud/keycloak" keycloak-bootstrap-credentials "$TALOS_CLOUD_NAMESPACE" \
    "username=${KEYCLOAK_ADMIN_USERNAME}" \
    "password=${KEYCLOAK_ADMIN_PASSWORD}" \
    "email=${KEYCLOAK_ADMIN_EMAIL}"

# ---------------------------------------------------------------------------
# Forgejo: database role, and the OIDC client it signs in with.
# ---------------------------------------------------------------------------
write_secret "$ROOT/talos-cloud/forgejo" forgejo-db-credentials "$TALOS_CLOUD_NAMESPACE" \
    "username=${FORGEJO_POSTGRESQL_USERNAME:-forgejo}" \
    "password=${FORGEJO_POSTGRESQL_PASSWORD}"
write_secret "$ROOT/talos-cloud/forgejo" forgejo-oidc-client "$TALOS_CLOUD_NAMESPACE" \
    "client-id=${FORGEJO_OIDC_CLIENT_ID:-forgejo}" \
    "client-secret=${FORGEJO_OIDC_CLIENT_SECRET}"

# ---------------------------------------------------------------------------
# Garage: RPC, admin and metrics tokens (the pod's initContainer injects them
# into garage.toml at start).
# ---------------------------------------------------------------------------
write_secret "$ROOT/talos-cloud/garage" garage-credentials "$TALOS_CLOUD_NAMESPACE" \
    "admin-token=${GARAGE_ADMIN_TOKEN}" \
    "metrics-token=${GARAGE_METRICS_TOKEN}" \
    "rpc-secret=${GARAGE_RPC_SECRET}"

# ---------------------------------------------------------------------------
# Nextcloud: admin and mail transit, database role, OIDC client, cache.
# ---------------------------------------------------------------------------
mail_derivation_key="${INBUXA_MAIL_DERIVATION_KEY:-}"
case "$mail_derivation_key" in
    "" | CHANGE_ME*) mail_derivation_key="${PLATFORM_NAME:-talos-cloud}-local-mail-derivation" ;;
esac
nextcloud_admin_password="$(local_value "${NEXTCLOUD_ADMIN_PASSWORD:-}" "${NEXTCLOUD_ADMIN_USERNAME:-admin}")"
write_secret "$ROOT/talos-cloud/nextcloud" nextcloud-credentials "$TALOS_CLOUD_NAMESPACE" \
    "nextcloud-username=${NEXTCLOUD_ADMIN_USERNAME:-admin}" \
    "nextcloud-password=${nextcloud_admin_password}" \
    "smtp-host=smtp4dev" \
    "smtp-username=" \
    "smtp-password=" \
    "mail-derivation-key=${mail_derivation_key}"
write_secret "$ROOT/talos-cloud/nextcloud" nextcloud-db-credentials "$TALOS_CLOUD_NAMESPACE" \
    "host=postgresql:5432" \
    "database=${NEXTCLOUD_POSTGRESQL_DATABASE:-nextcloud}" \
    "username=${NEXTCLOUD_POSTGRESQL_USERNAME:-nextcloud}" \
    "password=${NEXTCLOUD_POSTGRESQL_PASSWORD}"
write_secret "$ROOT/talos-cloud/nextcloud" nextcloud-oidc-client "$TALOS_CLOUD_NAMESPACE" \
    "client-id=nextcloud" \
    "client-secret=${NEXTCLOUD_OIDC_CLIENT_SECRET}"

# ---------------------------------------------------------------------------
# oauth2-proxy: the Keycloak client secret and the cookie key.
# ---------------------------------------------------------------------------
write_secret "$ROOT/talos-cloud/oauth2-proxy" oauth2-proxy-secrets "$TALOS_CLOUD_NAMESPACE" \
    "client-secret=${OAUTH2_PROXY_CLIENT_SECRET}" \
    "cookie-secret=${OAUTH2_PROXY_COOKIE_SECRET}"

# ---------------------------------------------------------------------------
# seeder: the environment its CronJob runs with.
# ---------------------------------------------------------------------------
write_secret "$ROOT/talos-cloud/seeder" seeder-env "$TALOS_CLOUD_NAMESPACE" \
    "TALOS_CLOUD_ENV=${TALOS_CLOUD_ENV}" \
    "FORGEJO_URL=https://git.${PLATFORM_DOMAIN}" \
    "TALOS_CLOUD_ISSUER=${TALOS_CLOUD_ISSUER}" \
    "TALOS_CLOUD_CORE_POSTGRESQL_DATABASE=${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}" \
    "KEYCLOAK_POSTGRESQL_DATABASE=${KEYCLOAK_POSTGRESQL_DATABASE:-keycloak}" \
    "KEYCLOAK_ADMIN_USERNAME=${KEYCLOAK_ADMIN_USERNAME}" \
    "KEYCLOAK_ADMIN_PASSWORD=${KEYCLOAK_ADMIN_PASSWORD}" \
    "KEYCLOAK_REALM_ADMIN_USERNAME=${KEYCLOAK_REALM_ADMIN_USERNAME}" \
    "OAUTH2_PROXY_CLIENT_SECRET=${OAUTH2_PROXY_CLIENT_SECRET}" \
    "INBUXA_URL=" \
    "INBUXA_ADMIN_PASSWORD=" \
    "INBUXA_MAIL_DERIVATION_KEY="

# ---------------------------------------------------------------------------
# Sites: database and dev inbox, social providers, usage hash, cloud import,
# and the sign-up sealing key. Generated values keep their existing secret.
# ---------------------------------------------------------------------------
write_secret "$ROOT/talos-cloud/sites" sites-core-db "$TALOS_CLOUD_NAMESPACE" \
    "host=postgresql" \
    "database=${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}" \
    "username=${TALOS_CLOUD_CORE_POSTGRESQL_USERNAME:-talos_cloud_core}" \
    "password=${TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD:-CHANGE_ME}"
write_secret "$ROOT/talos-cloud/sites" sites-mail "$TALOS_CLOUD_NAMESPACE" \
    "host=smtp4dev" \
    "port=1025" \
    "secure=false" \
    "user=" \
    "password="

previous_social="$(existing_value "$ROOT/talos-cloud/sites/sites-social.sops.yaml" '.stringData.providers')"
social_stub_secret=""
if [ -n "$previous_social" ]; then
    social_stub_secret="$(printf '%s' "$previous_social" | jq -r '.stub.clientSecret // empty')" ||
        fail "cannot parse the existing sites-social providers JSON; refusing to rotate the stub secret"
fi
[ -n "$social_stub_secret" ] || social_stub_secret="$(random_hex)"
providers_json="$(TALOS_CLOUD_ENV="$TALOS_CLOUD_ENV" STUB_SOCIAL_CLIENT_SECRET="$social_stub_secret" node -e '
    const { renderCatalog } = require("./src/apps/sites/social");
    process.stdout.write(JSON.stringify(renderCatalog(process.env, process.env.STUB_SOCIAL_CLIENT_SECRET || "")));
')"
[ -n "$providers_json" ] || fail "could not render the social identity providers"
write_secret "$ROOT/talos-cloud/sites" sites-social "$TALOS_CLOUD_NAMESPACE" \
    "providers=${providers_json}"

usage_secret="$(existing_value "$ROOT/talos-cloud/sites/sites-usage.sops.yaml" '.stringData["hash-secret"]')"
[ -n "$usage_secret" ] || usage_secret="$(openssl rand -base64 32 | tr -d '\n')"
write_secret "$ROOT/talos-cloud/sites" sites-usage "$TALOS_CLOUD_NAMESPACE" \
    "hash-secret=${usage_secret}"

import_key="$(existing_value "$ROOT/talos-cloud/sites/sites-import.sops.yaml" '.stringData.key')"
[ -n "$import_key" ] || import_key="$(openssl rand -base64 32 | tr -d '\n')"
import_capability_key="$(existing_value "$ROOT/talos-cloud/sites/sites-import.sops.yaml" '.stringData["capability-key"]')"
[ -n "$import_capability_key" ] || import_capability_key="$(openssl rand -base64 32 | tr -d '\n')"
import_clients="$(node -e '
    const { clientsFromEnv } = require("./src/apps/sites/import");
    process.stdout.write(JSON.stringify(clientsFromEnv(process.env)));
')"
[ -n "$import_clients" ] || import_clients="{}"
write_secret "$ROOT/talos-cloud/sites" sites-import "$TALOS_CLOUD_NAMESPACE" \
    "key=${import_key}" \
    "capability-key=${import_capability_key}" \
    "clients=${import_clients}" \
    "imap-host=smtp4dev" \
    "imap-port=1143" \
    "imap-secure=false" \
    "imap-user=" \
    "imap-password=" \
    "imap-shared=true"

signup_key="$(existing_value "$ROOT/talos-cloud/sites/signup-key.sops.yaml" '.stringData.key')"
[ -n "$signup_key" ] || signup_key="$(openssl rand -base64 32 | tr -d '\n')"
write_secret "$ROOT/talos-cloud/sites" signup-key "$TALOS_CLOUD_NAMESPACE" \
    "key=${signup_key}"

# ---------------------------------------------------------------------------
# Talk, Whiteboard, Euro-Office: generated-and-kept credentials.
# ---------------------------------------------------------------------------
talk_secret() { # <env-var> <existing-key>
    local env_var="$1" key="$2" value existing
    value="${!env_var:-}"
    case "$value" in
        "" | CHANGE_ME*)
            existing="$(existing_value "$ROOT/talos-cloud/talk/talk-credentials.sops.yaml" ".stringData[\"${key}\"]")"
            value="$existing"
            ;;
    esac
    [ -n "$value" ] || value="$(random_hex)"
    printf '%s' "$value"
}
signaling_secret="$(talk_secret TALK_SIGNALING_SECRET signaling-secret)"
turn_secret="$(talk_secret TALK_TURN_SECRET turn-secret)"
internal_secret="$(talk_secret TALK_INTERNAL_SECRET internal-secret)"
write_secret "$ROOT/talos-cloud/talk" talk-credentials "$TALOS_CLOUD_NAMESPACE" \
    "signaling-secret=${signaling_secret}" \
    "turn-secret=${turn_secret}" \
    "internal-secret=${internal_secret}"

janus_config="$(mktemp "${TMPDIR:-/tmp}/janus.XXXXXX")"
cleanup_files+=("$janus_config")
INTERNAL_SECRET="$internal_secret" envsubst '${INTERNAL_SECRET}' \
    < src/apps/talk/config/janus.jcfg >"$janus_config"
write_secret "$ROOT/talos-cloud/talk" talk-janus-config "$TALOS_CLOUD_NAMESPACE" \
    "janus.jcfg=$(cat "$janus_config")"
# Both mounts need a pod-template hash to roll.
janus_hash="$(sha256sum "$janus_config" | cut -c1-16)"
credentials_hash="$(printf '%s\n%s\n%s\n' "$signaling_secret" "$turn_secret" "$internal_secret" |
    sha256sum | cut -c1-16)"
hash_patch="$ROOT/talos-cloud/talk/config-hash.yaml"
{
    printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: talk\n'
    printf '  namespace: %s\nspec:\n  template:\n    metadata:\n' "$TALOS_CLOUD_NAMESPACE"
    printf '      annotations:\n        talos-cloud-config-hash: "%s"\n' "$janus_hash"
    printf '        talos-cloud-credentials-hash: "%s"\n' "$credentials_hash"
} > "$hash_patch"
printf 'hashed %s\n' "$hash_patch"
turn_hash_patch="$ROOT/talos-cloud/talk/turn-credentials-hash.yaml"
{
    printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: talk-turn\n'
    printf '  namespace: %s\nspec:\n  template:\n    metadata:\n' "$TALOS_CLOUD_NAMESPACE"
    printf '      annotations:\n        talos-cloud-credentials-hash: "%s"\n' "$credentials_hash"
} > "$turn_hash_patch"
printf 'hashed %s\n' "$turn_hash_patch"

whiteboard_jwt="${WHITEBOARD_JWT_SECRET:-}"
case "$whiteboard_jwt" in
    "" | CHANGE_ME*)
        whiteboard_jwt="$(existing_value "$ROOT/talos-cloud/whiteboard/whiteboard-credentials.sops.yaml" '.stringData["jwt-secret"]')"
        ;;
esac
[ -n "$whiteboard_jwt" ] || whiteboard_jwt="$(random_hex)"
write_secret "$ROOT/talos-cloud/whiteboard" whiteboard-credentials "$TALOS_CLOUD_NAMESPACE" \
    "jwt-secret=${whiteboard_jwt}"

euro_jwt="${EURO_OFFICE_JWT_SECRET:-}"
case "$euro_jwt" in
    "" | CHANGE_ME*)
        euro_jwt="$(existing_value "$ROOT/talos-cloud/euro-office/euro-office-credentials.sops.yaml" '.stringData["jwt-secret"]')"
        ;;
esac
[ -n "$euro_jwt" ] || euro_jwt="$(random_hex)"
write_secret "$ROOT/talos-cloud/euro-office" euro-office-credentials "$TALOS_CLOUD_NAMESPACE" \
    "jwt-secret=${euro_jwt}" \
    "db-name=${EURO_OFFICE_POSTGRESQL_DATABASE:-eurooffice}" \
    "db-user=${EURO_OFFICE_POSTGRESQL_USERNAME:-eurooffice}" \
    "db-password=${EURO_OFFICE_POSTGRESQL_PASSWORD}"

# ---------------------------------------------------------------------------
# Traefik and CrowdSec: the dashboard's basic-auth hash and the shared bouncer
# key (both namespaces read the same key).
# ---------------------------------------------------------------------------
dashboard_password="$(local_value "${TRAEFIK_DASHBOARD_PASSWORD:-}" "${ADMIN_USER}")"
bcrypt_hash() { # <user> <password>
    local user="$1" pass="$2" hash=""
    if command -v htpasswd >/dev/null 2>&1; then
        htpasswd -nbBC 10 "$user" "$pass"
        return
    fi
    hash="$(U="$user" P="$pass" python3 -c "
import os, bcrypt
print(f\"{os.environ['U']}:{bcrypt.hashpw(os.environ['P'].encode(), bcrypt.gensalt(rounds=10)).decode()}\")
" 2>/dev/null)" || hash=""
    if [ -z "$hash" ] && command -v docker >/dev/null 2>&1; then
        hash="$(docker run --rm httpd:2.4-alpine htpasswd -nbBC 10 "$user" "$pass" 2>/dev/null)" || hash=""
    fi
    [ -n "$hash" ] || fail "cannot hash the password: need htpasswd, python3-bcrypt or docker"
    printf '%s\n' "$hash"
}
# bcrypt salts every hash differently, so keep the existing hash unless the
# operator set an explicit password: re-running must not roll Traefik.
dashboard_users=""
if [ -z "${TRAEFIK_DASHBOARD_PASSWORD:-}" ]; then
    dashboard_users="$(existing_value "$ROOT/kube-system/traefik/traefik-dashboard-basic-auth.sops.yaml" '.stringData.users')"
fi
[ -n "$dashboard_users" ] || dashboard_users="$(bcrypt_hash "$ADMIN_USER" "$dashboard_password")"
write_secret "$ROOT/kube-system/traefik" traefik-dashboard-basic-auth kube-system \
    "users=${dashboard_users}"

bouncer_key="${CROWDSEC_BOUNCER_KEY:-}"
case "$bouncer_key" in
    "" | CHANGE_ME*)
        bouncer_key="$(existing_value "$ROOT/kube-system/traefik/crowdsec-bouncer-key.sops.yaml" '.stringData.BOUNCER_KEY_traefik')"
        if [ -z "$bouncer_key" ]; then
            bouncer_key="$(existing_value "$ROOT/talos-cloud/crowdsec/crowdsec-keys.sops.yaml" '.stringData.BOUNCER_KEY_traefik')"
        fi
        ;;
esac
[ -n "$bouncer_key" ] || bouncer_key="$(random_hex)"
write_secret "$ROOT/kube-system/traefik" crowdsec-bouncer-key kube-system \
    "BOUNCER_KEY_traefik=${bouncer_key}"
write_secret "$ROOT/talos-cloud/crowdsec" crowdsec-keys "$TALOS_CLOUD_NAMESPACE" \
    "BOUNCER_KEY_traefik=${bouncer_key}"

# ---------------------------------------------------------------------------
# Argo CD: the OIDC client secret the realm carries.
# ---------------------------------------------------------------------------
write_secret "$ROOT/argocd/argocd" argocd-oidc argocd \
    "clientSecret=${ARGOCD_OIDC_CLIENT_SECRET}"

echo "Local GitOps secrets are written under $ROOT"
