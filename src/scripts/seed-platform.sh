#!/usr/bin/env bash
# Seeds a development platform so it is usable straight after `make apply`:
#
#   - one Forgejo account per Keycloak user, bound to the OIDC login source
#   - one `<user>/site` repository per user, seeded from the website template
#   - one public OAuth2 application for Decap CMS
#
# Idempotent: re-running it converges on the same state.
set -euo pipefail

fail() {
    echo "SEED FAILED: $1" >&2
    exit 1
}

# The pass writes the OAuth2 client's secret and signs in as the master-realm
# admin, and the CronJob runs it with the values the seeder Secret carries.
# shellcheck source=src/scripts/template-secrets.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/template-secrets.sh"
refuse_template_secret KEYCLOAK_ADMIN_PASSWORD || exit 1
refuse_template_secret OAUTH2_PROXY_CLIENT_SECRET || exit 1

# The shared app rule, so the seeder agrees with what is deployed about
# which mail server (smtp4dev, Inbuxa or none) an environment runs.
# shellcheck source=src/scripts/app-applies.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/app-applies.sh"

# Validated before any side effect: a wrong issuer must stop
# the seed, not leave half a reconcile behind.
ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
if [[ ! "${ISSUER}" =~ ^https?://[^/[:space:]]+(/|$) ]]; then
    fail "TALOS_CLOUD_ISSUER must be an absolute URL: ${ISSUER}"
fi
case "${ISSUER}" in
*\?* | *\#*) fail "TALOS_CLOUD_ISSUER must not carry a query or fragment: ${ISSUER}" ;;
*/./* | */../* | */. | */..) fail "TALOS_CLOUD_ISSUER must not contain dot segments: ${ISSUER}" ;;
esac
case "${ISSUER}" in
*/realms/*) ;;
*) fail "TALOS_CLOUD_ISSUER must be a realm issuer (…/realms/<realm>): ${ISSUER}" ;;
esac
REALM="${ISSUER##*/realms/}"
case "${REALM}" in
"" | */*) fail "TALOS_CLOUD_ISSUER must end at the realm name: ${ISSUER}" ;;
esac
# The imported realm is the platform's name: allowing another would make one
# run mutate the old realm and the new one.
[ "${REALM}" = "${PLATFORM_NAME:-talos-cloud}" ] || fail "TALOS_CLOUD_ISSUER must name the realm ${PLATFORM_NAME:-talos-cloud}: ${ISSUER}"
AUTH_ORIGIN="${ISSUER%/realms/${REALM}}"

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
TEMPLATE_DIR="src/apps/sites/template"
PLATFORM_DIR="src/apps/sites/platform"
# A workstation reaches the cluster through the checkout's kubeconfig; the
# CronJob that runs this in-cluster reaches it through its ServiceAccount.
KUBECTL=(kubectl)
if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi

# A Keycloak username is the address Talos Cloud issued; the forge rejects an `@`, so
# every forge path and comparison is built from its local part instead.
forge_login() {
    printf '%s' "${1%%@*}"
}

TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"
# The issuer's host is auth.<environment domain> (auth.talos-cloud.local,
# auth.stg.talos-cloud.eu, auth.talos-cloud.eu): the domain is what follows
# after that first label. An explicit PLATFORM_DOMAIN wins when a caller sets it.
issuer_host="${TALOS_CLOUD_ISSUER#*://}"
issuer_host="${issuer_host%%/*}"
issuer_host="${issuer_host%%:*}"
if [ -n "${PLATFORM_DOMAIN:-}" ]; then
    TALOS_CLOUD_DOMAIN="${PLATFORM_DOMAIN}"
elif [ "${issuer_host%%.*}" = "auth" ] && [ "${issuer_host#*.}" != "${issuer_host}" ]; then
    TALOS_CLOUD_DOMAIN="${issuer_host#*.}"
else
    IFS='.' read -ra issuer_labels <<<"${issuer_host}"
    issuer_label_count="${#issuer_labels[@]}"
    if [ "${issuer_label_count}" -ge 2 ]; then
        TALOS_CLOUD_DOMAIN="${issuer_labels[issuer_label_count - 2]}.${issuer_labels[issuer_label_count - 1]}"
    else
        TALOS_CLOUD_DOMAIN="${issuer_host}"
    fi
fi
# The same domain, escaped for the jsonpath labels carry.
TALOS_CLOUD_DOMAIN_RE="${TALOS_CLOUD_DOMAIN//./\\.}"
FORGEJO_URL="${FORGEJO_URL:-https://git.${TALOS_CLOUD_DOMAIN}}"
OPS_USER="${PLATFORM_NAME:-talos-cloud}-ops"
# kcadm logs in with the bootstrap credentials; in development the password is
# the username, so the fallback covers a Secret that has not caught up yet.
if [ "${TALOS_CLOUD_ENV}" = "local" ]; then
    seed_master_pass="${KEYCLOAK_ADMIN_USERNAME}"
else
    seed_master_pass="${KEYCLOAK_ADMIN_PASSWORD}"
fi

forgejo() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/forgejo -- forgejo -w /data "$@"
}

nextcloud_occ() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php /var/www/html/occ "$@"
}

# my-username: the login a person chose is the hostname they get. Letters, digits
# and dashes, lowercased; an organisation's hostname comes from its group name.
slugify_name() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9]\+/-/g' -e 's/^-//' -e 's/-$//'
}

secret_exists_in_cluster() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret "$1" >/dev/null 2>&1
}

deployment_present_or_fail() { # <name>; returns 1 only for a genuine NotFound
    local err
    if err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "$1" -o name 2>&1 >/dev/null)"; then
        return 0
    fi
    case "${err}" in
        *"not found"* | *NotFound*) return 1 ;;
        *) fail "could not read deployment $1: ${err}" ;;
    esac
}

restart_workload() {
    if ! deployment_present_or_fail "$1"; then return 0; fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/"$1" >/dev/null
    # Paused for account removal: it is scaled back up after the user list moves.
    if [ "$1" = sites-sync ] && [ "${sites_sync_paused:-no}" = yes ]; then
        return 0
    fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/"$1" --timeout=180s >/dev/null
}

secret_value() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret "$1" \
        -o jsonpath="{.data.$2}" 2>/dev/null | base64 -d 2>/dev/null || true
}

# Reads one key out of an existing Secret, failing on an API error instead of
# reading it as empty, so a transient read never looks like a missing value.
secret_value_or_fail() { # <secret> <key>
    local json raw
    if ! json="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret "$1" -o json 2>/dev/null)"; then
        return 1
    fi
    if ! printf '%s' "${json}" | jq -e . >/dev/null 2>&1; then
        return 1
    fi
    raw="$(jq -r --arg key "$2" '.data[$key] // ""' <<<"${json}")" || return 1
    [ -n "${raw}" ] || return 0
    printf '%s' "${raw}" | base64 -d
}

# Probes a Secret separately so a transient API error is never read as "no
# Secret yet" and never rotates a token a running pod still holds.
secret_present_or_fail() {
    local err
    if err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret "$1" -o name 2>&1 >/dev/null)"; then
        return 0
    fi
    case "${err}" in
        *"not found"* | *NotFound*) return 1 ;;
        *) fail "could not read secret $1: ${err}" ;;
    esac
}

api() {
    curl -sS -H "Authorization: token ${TOKEN}" -H 'Content-Type: application/json' "$@"
}

# --- Inbuxa mail server -----------------------------------------------------
#
# Inbuxa runs in the environments its ENVIRONMENTS lists (staging and prod).
# The seeded administrator reconciles one mailbox per realm member over the
# admin API. Consumers authenticate with Inbuxa app passwords (x:AppPassword):
# the server generates each secret once, and the seeder tags it with a
# description carrying a fingerprint of the secret a consumer holds, so a
# re-run converges on that credential or rotates it when the value cannot be
# verified. The seeder also reconciles the domain's publishRecords on
# already-seeded stores. JMAP and the admin API take bearer tokens, not HTTP
# Basic: the seeder signs in with the inbuxa-seeder Keycloak service-account
# token (it survives the domain's switch to the OIDC directory) and falls back
# to Inbuxa's own password PKCE sign-in at /api/auth while the domain is
# internal.
# The seed talks to the admin API through the pod-publishing admin Service, not
# the readiness-gated public one: a banned readiness probe would hide the pod
# from http://inbuxa:8080 and the seeder could never add the allowed IP. Map
# the legacy URLs already written into older seeder-env secrets (the old
# inbuxa-admin name now belongs to the console Service).
INBUXA_URL="${INBUXA_URL:-http://inbuxa-admin-api:8080}"
case "${INBUXA_URL%/}" in
http://inbuxa:8080 | http://inbuxa | http://inbuxa-admin:8080)
    INBUXA_URL="http://inbuxa-admin-api:8080"
    ;;
esac
INBUXA_ACCESS_TOKEN="${INBUXA_ACCESS_TOKEN:-}"
# Operator switch for the domain's sign-in directory; off keeps the internal
# directory and is also the rollback path. `1`/`true`/`yes`/`on` turns it on.
INBUXA_DIRECTORY_SSO="${INBUXA_DIRECTORY_SSO:-0}"

inbuxa_password_configured() {
    [ -n "${INBUXA_ADMIN_PASSWORD:-}" ] && [[ "${INBUXA_ADMIN_PASSWORD}" != CHANGE_ME* ]]
}

inbuxa_has_credentials() {
    if inbuxa_password_configured; then
        return 0
    fi
    if declare -F secret_present_or_fail >/dev/null 2>&1 &&
        secret_present_or_fail inbuxa-seeder; then
        return 0
    fi
    return 1
}

# Inbuxa's own auth server, not Keycloak. This is the sign-in while the domain
# keeps the internal directory (and after a rollback to it).
inbuxa_sign_in() {
    local redirect verifier challenge pw_file body_file code
    redirect="https://mail-admin.${TALOS_CLOUD_DOMAIN}/oauth/callback"
    verifier="$(openssl rand -base64 48 | tr '+/' '-_' | tr -d '=\n')" || return 1
    challenge="$(printf '%s' "${verifier}" | openssl dgst -sha256 -binary |
        openssl base64 -A | tr '+/' '-_' | tr -d '=')" || return 1
    pw_file="$(mktemp)"
    body_file="$(mktemp)"
    (umask 077 && printf '%s' "${INBUXA_ADMIN_PASSWORD:-}" > "${pw_file}") || {
        rm -f "${pw_file}" "${body_file}"
        return 1
    }
    if ! (umask 077 && jq -nc \
        --arg account "admin@${TALOS_CLOUD_DOMAIN}" \
        --rawfile secret "${pw_file}" \
        --arg redirect "${redirect}" \
        --arg challenge "${challenge}" \
        '{
            type: "authCode", accountName: $account, accountSecret: $secret,
            clientId: "inbuxa-admin", redirectUri: $redirect,
            codeChallenge: $challenge, codeChallengeMethod: "S256"
        }' > "${body_file}"); then
        rm -f "${pw_file}" "${body_file}"
        return 1
    fi
    rm -f "${pw_file}"
    code="$(curl -fsS --max-time 20 -H 'Content-Type: application/json' \
        --data-binary "@${body_file}" "${INBUXA_URL}/api/auth" 2>/dev/null |
        jq -re 'select(.type == "authenticated") | .client_code')" || {
        rm -f "${body_file}"
        return 1
    }
    rm -f "${body_file}"
    curl -fsS --max-time 20 \
        --data-urlencode 'grant_type=authorization_code' \
        --data-urlencode 'client_id=inbuxa-admin' \
        --data-urlencode "code=${code}" \
        --data-urlencode "redirect_uri=${redirect}" \
        --data-urlencode "code_verifier=${verifier}" \
        "${INBUXA_URL}/auth/token" 2>/dev/null |
        jq -re '.access_token // empty'
}

# The inbuxa-seeder Keycloak client is a confidential service account: a
# client-credentials token carries the inbuxa audience and preferred_username
# "service-account-inbuxa-seeder". The Secret is published by the keycloak
# client reconciliation in this script.
inbuxa_seeder_token() {
    local client_id client_secret issuer token
    declare -F secret_present_or_fail >/dev/null 2>&1 || {
        echo "inbuxa-seeder Secret support is unavailable" >&2
        return 1
    }
    if ! secret_present_or_fail inbuxa-seeder; then
        echo "inbuxa-seeder Secret is absent" >&2
        return 1
    fi
    client_id="$(secret_value_or_fail inbuxa-seeder client-id)" || return 1
    client_secret="$(secret_value_or_fail inbuxa-seeder client-secret)" || return 1
    issuer="$(secret_value_or_fail inbuxa-seeder issuer)" || return 1
    if [ -z "${client_id}" ] || [ -z "${client_secret}" ] || [ -z "${issuer}" ]; then
        echo "inbuxa-seeder Secret is incomplete" >&2
        return 1
    fi
    if ! token="$(curl -fsS --max-time 20 -X POST \
        --data-urlencode 'grant_type=client_credentials' \
        --data-urlencode "client_id=${client_id}" \
        --data-urlencode "client_secret=${client_secret}" \
        "${issuer%/}/protocol/openid-connect/token" 2>/dev/null |
        jq -re '.access_token // empty')"; then
        echo "Keycloak client_credentials exchange for inbuxa-seeder failed" >&2
        return 1
    fi
    if [ -z "${token}" ]; then
        echo "Keycloak returned no token for inbuxa-seeder" >&2
        return 1
    fi
    printf '%s' "${token}"
}

inbuxa_jmap_request() { # <bearer token> <methodCalls json array>
    local token="$1" calls="$2" request cfg body
    request="$(printf '%s' "${calls}" |
        jq -nc '{using: ["urn:ietf:params:jmap:core", "urn:inbuxa:jmap:registry"], methodCalls: input}')" || return 1
    cfg="$(mktemp)"
    (umask 077 && printf 'header = "Authorization: Bearer %s"\n' "${token}" > "${cfg}") || {
        rm -f "${cfg}"
        return 1
    }
    if ! body="$(printf '%s' "${request}" | curl -fsS --max-time 20 -K "${cfg}" \
        -H 'Content-Type: application/json' --data-binary @- "${INBUXA_URL}/jmap" 2>/dev/null |
        jq -ce '.methodResponses')"; then
        rm -f "${cfg}"
        return 1
    fi
    rm -f "${cfg}"
    printf '%s' "${body}"
}

inbuxa_token_accepted() { # <bearer token>; the server accepts it for a JMAP read
    local token="$1" resp detail
    [ -n "${token}" ] || return 1
    if ! resp="$(inbuxa_jmap_request "${token}" '[["x:Domain/query", {}, "probe"]]')"; then
        echo "JMAP rejected the bearer token (HTTP or validation error)" >&2
        return 1
    fi
    if ! inbuxa_response_ok x:Domain/query <<<"${resp}"; then
        detail="$(jq -r '
            [.[] | select(.[0] == "error")][0][1]
            | if . == null then empty
              else ((.type // "error") + (if .description then ": " + .description else "" end))
              end
            | split("\n")[0]
        ' <<<"${resp}" 2>/dev/null)"
        echo "JMAP token probe refused: ${detail:-no x:Domain/query response}" >&2
        return 1
    fi
}

# A server-issued token stays valid after the domain switches directory (Inbuxa
# DIR-8), so the flip run keeps using the token it authenticated with. Later
# runs prefer the Keycloak service token (the OIDC directory only accepts it)
# and fall back to the internal password sign-in until the directory is OIDC.
inbuxa_authenticate() {
    local token kc_err pw_err kc_note pw_note
    kc_err="$(mktemp)"
    pw_err="$(mktemp)"
    if token="$(inbuxa_seeder_token 2>"${kc_err}")" &&
        inbuxa_token_accepted "${token}" 2>>"${kc_err}"; then
        rm -f "${kc_err}" "${pw_err}"
        printf '%s' "${token}"
        return 0
    fi
    kc_note="$(tr '\n' ' ' <"${kc_err}" | sed 's/[[:space:]]*$//')"
    [ -n "${kc_note}" ] || kc_note="service token refused"
    if token="$(inbuxa_sign_in 2>"${pw_err}")" &&
        inbuxa_token_accepted "${token}" 2>>"${pw_err}"; then
        rm -f "${kc_err}" "${pw_err}"
        printf '%s' "${token}"
        return 0
    fi
    pw_note="$(tr '\n' ' ' <"${pw_err}" | sed 's/[[:space:]]*$//')"
    [ -n "${pw_note}" ] || pw_note="password sign-in refused"
    rm -f "${kc_err}" "${pw_err}"
    echo "WARN: Inbuxa sign-in failed: inbuxa-seeder (${kc_note}); password (${pw_note})" >&2
    return 1
}

inbuxa_jmap() { # <methodCalls json array>
    local calls="$1" token
    token="${INBUXA_ACCESS_TOKEN:-}"
    if [ -z "${token}" ]; then
        token="$(inbuxa_authenticate)" || return 1
    fi
    inbuxa_jmap_request "${token}" "${calls}"
}

inbuxa_response_ok() { # <method name>; a valid response for that method, no error call
    jq -e --arg method "$1" 'any(.[]; .[0] == $method) and all(.[]; .[0] != "error")' >/dev/null 2>&1
}

inbuxa_domain_id() {
    local resp
    resp="$(inbuxa_jmap "$(jq -nc --arg domain "${TALOS_CLOUD_DOMAIN}" '[
        ["x:Domain/query", {filter: {name: $domain}}, "dq"],
        ["x:Domain/get", {"#ids": {resultOf: "dq", name: "x:Domain/query", path: "/ids"}, properties: ["name"]}, "dg"]
    ]')")" || return 1
    inbuxa_response_ok x:Domain/get <<<"${resp}" || return 1
    jq -r --arg domain "${TALOS_CLOUD_DOMAIN}" '
        [[.[] | select(.[0] == "x:Domain/get")][0][1].list[]?
        | select(.name == $domain) | .id][0] // empty' <<<"${resp}"
}

# Nothing here publishes spf: the mail domains' apex TXT rrsets belong to the
# infra root (SPF plus the Google Postmaster verification), one owner per set.
inbuxa_publish_records() {
    jq -nc '{
        dkim: true, mx: true, dmarc: true, tlsRpt: true,
        srv: true, mtaSts: true, autoConfig: true,
        autoConfigLegacy: true, autoDiscover: true
    }'
}

# Existing stores were seeded once and `--seed` never reapplies, so new
# records and front-proxy settings are reconciled over the admin API on every
# pass.
inbuxa_reconcile_domain_records() { # <domainId>
    local domain_id="$1" records resp
    records="$(inbuxa_publish_records)" || return 1
    resp="$(inbuxa_jmap "$(jq -nc --arg id "${domain_id}" --argjson records "${records}" '[
        ["x:Domain/set", {update: {($id): {"dnsManagement/publishRecords": $records}}}, "ds"]
    ]')")" || return 1
    jq -e --arg id "${domain_id}" '
        [.[] | select(.[0] == "x:Domain/set")][0][1]
        | ((.updated // {}) | has($id)) and ((.notUpdated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1
}

# A front proxy hides the real visitor's address from the ban logic: a small
# number of failed requests looked like the proxy itself and got it banned.
# Telling HTTP to read the Forwarded header fixes the visitor's address, and
# allowing the cluster pod network (kubelet probes, Traefik and host traffic)
# is the safety net for any request that arrives without the header.
inbuxa_reconcile_http_forwarded() {
    local resp
    resp="$(inbuxa_jmap "$(jq -nc '[
        ["x:Http/set", {update: {singleton: {useXForwarded: true}}}, "hf"]
    ]')")" || return 1
    jq -e '
        [.[] | select(.[0] == "x:Http/set")][0][1]
        | ((.updated // {}) | has("singleton")) and ((.notUpdated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1
}

inbuxa_allowed_ip_id() { # <address>; existing AllowedIp id or empty
    local address="$1" resp
    resp="$(inbuxa_jmap "$(jq -nc --arg address "${address}" '[
        ["x:AllowedIp/query", {filter: {address: $address}}, "aq"],
        ["x:AllowedIp/get", {"#ids": {resultOf: "aq", name: "x:AllowedIp/query", path: "/ids"}, properties: ["address"]}, "ag"]
    ]')")" || return 1
    inbuxa_response_ok x:AllowedIp/get <<<"${resp}" || return 1
    jq -r --arg address "${address}" '
        [[.[] | select(.[0] == "x:AllowedIp/get")][0][1].list[]?
        | select(.address == $address) | .id][0] // empty' <<<"${resp}"
}

inbuxa_reconcile_allowed_ip() { # <address>
    local address="$1" id resp
    id="$(inbuxa_allowed_ip_id "${address}")" || return 1
    if [ -n "${id}" ]; then
        return 0
    fi
    resp="$(inbuxa_jmap "$(jq -nc --arg address "${address}" '[
        ["x:AllowedIp/set", {create: {allow: {
            address: $address,
            reason: "Talos Cloud pod network (kubelet probes, Traefik, host traffic)"
        }}}, "ac"]
    ]')")" || return 1
    jq -e '
        [.[] | select(.[0] == "x:AllowedIp/set")][0][1]
        | ((.created // {}) | has("allow")) and ((.notCreated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1
}

# INBUXA_LISTENER_PORTS seeds the listeners only into a store that has none,
# so an existing store keeps what it was seeded with; the pop3s listener
# (which the autodiscover answers already advertise) is added here.
inbuxa_reconcile_pop3s_listener() {
    local resp id
    resp="$(inbuxa_jmap '[
        ["x:NetworkListener/query", {}, "lq"],
        ["x:NetworkListener/get", {"#ids": {"resultOf": "lq", "name": "x:NetworkListener/query", "path": "/ids"}, "properties": ["name"]}, "lg"]
    ]')" || return 1
    inbuxa_response_ok x:NetworkListener/get <<<"${resp}" || return 1
    id="$(jq -r '
        [[.[] | select(.[0] == "x:NetworkListener/get")][0][1].list[]?
        | select(.name == "pop3s") | .id][0] // empty' <<<"${resp}")"
    if [ -n "${id}" ]; then
        return 0
    fi
    resp="$(inbuxa_jmap '[
        ["x:NetworkListener/set", {"create": {"pop3s": {
            "name": "pop3s",
            "bind": {"[::]:995": true},
            "protocol": "pop3",
            "useTls": true,
            "tlsImplicit": true
        }}}, "lc"]
    ]')" || return 1
    jq -e '
        [.[] | select(.[0] == "x:NetworkListener/set")][0][1]
        | ((.created // {}) | has("pop3s")) and ((.notCreated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1
}

# The domain's sign-in directory switch. Off (the default) keeps the internal
# directory, which is also the rollback path; the directory itself is always
# reconciled so an operator only has to flip the flag.
inbuxa_directory_sso_enabled() {
    case "${INBUXA_DIRECTORY_SSO:-0}" in
    1 | true | TRUE | yes | YES | on | ON) return 0 ;;
    0 | false | FALSE | no | NO | off | OFF | "") return 1 ;;
    *)
        echo "WARN: INBUXA_DIRECTORY_SSO must be 1/0, true/false, yes/no or on/off; treating '${INBUXA_DIRECTORY_SSO}' as off" >&2
        return 1
        ;;
    esac
}

# x:Directory has no queryable index beyond memberTenantId, so the reconciler
# lists every directory and matches the Keycloak OIDC one by issuer.
inbuxa_directory_payload() {
    jq -nc --arg issuer "${ISSUER}" --arg domain "${TALOS_CLOUD_DOMAIN}" '{
        "@type": "Oidc",
        description: "Talos Cloud Keycloak",
        issuerUrl: $issuer,
        requireAudience: "inbuxa",
        requireScopes: {openid: true, email: true},
        claimUsername: "preferred_username",
        usernameDomain: $domain,
        claimName: "name",
        claimGroups: "groups"
    }'
}

inbuxa_directory_json() { # matching Oidc directory object or empty
    local resp
    resp="$(inbuxa_jmap '[
        ["x:Directory/get", {"ids": null}, "dg"]
    ]')" || return 1
    inbuxa_response_ok x:Directory/get <<<"${resp}" || return 1
    jq -c --arg issuer "${ISSUER}" '
        [[.[] | select(.[0] == "x:Directory/get")][0][1].list[]?
        | select((."@type" // "") == "Oidc" and (.issuerUrl // "") == $issuer)
        | select(.id != null)][0] // empty' <<<"${resp}"
}

inbuxa_reconcile_directory() { # prints the directory id
    local payload existing dir_id current desired resp
    payload="$(inbuxa_directory_payload)" || return 1
    existing="$(inbuxa_directory_json)" || return 1
    if [ -z "${existing}" ]; then
        resp="$(inbuxa_jmap "$(jq -nc --argjson dir "${payload}" '[
            ["x:Directory/set", {create: {keycloak: $dir}}, "dc"]
        ]')")" || return 1
        if ! jq -e '
            [.[] | select(.[0] == "x:Directory/set")][0][1]
            | ((.created // {}) | has("keycloak")) and ((.notCreated // {}) | length) == 0' \
            <<<"${resp}" >/dev/null 2>&1; then
            return 1
        fi
        dir_id="$(jq -r '[.[] | select(.[0] == "x:Directory/set")][0][1].created.keycloak.id // empty' <<<"${resp}")"
        [ -n "${dir_id}" ] || return 1
        echo "    directory created (Keycloak OIDC)" >&2
        printf '%s\n' "${dir_id}"
        return 0
    fi
    dir_id="$(jq -r '.id // empty' <<<"${existing}")"
    [ -n "${dir_id}" ] || return 1
    current="$(jq -Sc '{description,issuerUrl,requireAudience,requireScopes,claimUsername,usernameDomain,claimName,claimGroups}' <<<"${existing}")" || return 1
    desired="$(jq -Sc '{description,issuerUrl,requireAudience,requireScopes,claimUsername,usernameDomain,claimName,claimGroups}' <<<"${payload}")" || return 1
    if [ "${current}" != "${desired}" ]; then
        resp="$(inbuxa_jmap "$(jq -nc --arg id "${dir_id}" --argjson dir "${payload}" '[
            ["x:Directory/set", {update: {($id): ($dir | del(."@type"))}}, "du"]
        ]')")" || return 1
        if ! jq -e --arg id "${dir_id}" '
            [.[] | select(.[0] == "x:Directory/set")][0][1]
            | ((.updated // {}) | has($id)) and ((.notUpdated // {}) | length) == 0' \
            <<<"${resp}" >/dev/null 2>&1; then
            return 1
        fi
        echo "    directory current (Keycloak OIDC updated)" >&2
    fi
    printf '%s\n' "${dir_id}"
}

inbuxa_domain_directory_id() { # <domainId>; current directory id or empty
    local domain_id="$1" resp
    resp="$(inbuxa_jmap "$(jq -nc --arg id "${domain_id}" '[
        ["x:Domain/get", {ids: [$id], properties: ["name", "directoryId"]}, "dg"]
    ]')")" || return 1
    inbuxa_response_ok x:Domain/get <<<"${resp}" || return 1
    jq -r --arg id "${domain_id}" '
        [[.[] | select(.[0] == "x:Domain/get")][0][1].list[]?
        | select(.id == $id)][0]
        | (.directoryId // "")' <<<"${resp}"
}

inbuxa_authentication_directory_id() { # current server-default directory id or empty
    local resp
    resp="$(inbuxa_jmap '[
        ["x:Authentication/get", {"ids": ["singleton"], "properties": ["directoryId"]}, "ag"]
    ]')" || return 1
    inbuxa_response_ok x:Authentication/get <<<"${resp}" || return 1
    jq -r '
        [[.[] | select(.[0] == "x:Authentication/get")][0][1].list[]?
        | select(.id == "singleton")][0]
        | (.directoryId // "")' <<<"${resp}"
}

# Members' email is their secondary address (DIR-2):
# the default resolves a token's unknown domain.
inbuxa_reconcile_default_directory() { # <directoryId>
    local directory_id="$1" desired current resp
    if inbuxa_directory_sso_enabled; then
        desired="${directory_id}"
    else
        desired=""
    fi
    current="$(inbuxa_authentication_directory_id)" || return 1
    if [ "${current}" = "${desired}" ]; then
        return 0
    fi
    if [ -n "${desired}" ]; then
        resp="$(inbuxa_jmap "$(jq -nc --arg dir "${desired}" '[
            ["x:Authentication/set", {update: {singleton: {directoryId: $dir}}}, "as"]
        ]')")" || return 1
    else
        resp="$(inbuxa_jmap "$(jq -nc '[
            ["x:Authentication/set", {update: {singleton: {directoryId: null}}}, "as"]
        ]')")" || return 1
    fi
    if ! jq -e '
        [.[] | select(.[0] == "x:Authentication/set")][0][1]
        | ((.updated // {}) | has("singleton")) and ((.notUpdated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1; then
        return 1
    fi
    if [ -n "${desired}" ]; then
        echo "    directory default switched to Keycloak OIDC" >&2
    else
        echo "    directory default restored to internal" >&2
    fi
}

inbuxa_reconcile_domain_directory() { # <domainId> <directoryId>
    local domain_id="$1" directory_id="$2" desired current resp
    if inbuxa_directory_sso_enabled; then
        desired="${directory_id}"
    else
        desired=""
    fi
    current="$(inbuxa_domain_directory_id "${domain_id}")" || return 1
    if [ "${current}" != "${desired}" ]; then
        if [ -n "${desired}" ]; then
            resp="$(inbuxa_jmap "$(jq -nc --arg id "${domain_id}" --arg dir "${desired}" '[
                ["x:Domain/set", {update: {($id): {directoryId: $dir}}}, "ds"]
            ]')")" || return 1
        else
            resp="$(inbuxa_jmap "$(jq -nc --arg id "${domain_id}" '[
                ["x:Domain/set", {update: {($id): {directoryId: null}}}, "ds"]
            ]')")" || return 1
        fi
        if ! jq -e --arg id "${domain_id}" '
            [.[] | select(.[0] == "x:Domain/set")][0][1]
            | ((.updated // {}) | has($id)) and ((.notUpdated // {}) | length) == 0' \
            <<<"${resp}" >/dev/null 2>&1; then
            return 1
        fi
        if [ -n "${desired}" ]; then
            echo "    directory switched to Keycloak OIDC" >&2
        else
            echo "    directory restored to internal" >&2
        fi
    fi
    inbuxa_reconcile_default_directory "${directory_id}"
}

inbuxa_reconcile_domain() {
    local domain_id directory_id
    if ! inbuxa_has_credentials; then
        echo "WARN: Inbuxa credentials are missing; DNS records not reconciled yet" >&2
        return 1
    fi
    INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)" || return 1
    domain_id="$(inbuxa_domain_id)" || return 1
    if [ -z "${domain_id}" ]; then
        echo "WARN: Inbuxa has no ${TALOS_CLOUD_DOMAIN} domain yet; DNS records not reconciled" >&2
        return 1
    fi
    if ! inbuxa_reconcile_domain_records "${domain_id}"; then
        echo "WARN: Inbuxa could not reconcile the domain's published DNS records" >&2
        return 1
    fi
    if ! inbuxa_reconcile_http_forwarded; then
        echo "WARN: Inbuxa could not enable the Forwarded header for HTTP" >&2
        return 1
    fi
    if ! inbuxa_reconcile_allowed_ip "10.42.0.0/16"; then
        echo "WARN: Inbuxa could not allow the cluster pod network 10.42.0.0/16" >&2
        return 1
    fi
    if ! inbuxa_reconcile_pop3s_listener; then
        echo "WARN: Inbuxa could not add the pop3s listener to the store" >&2
        return 1
    fi
    directory_id="$(inbuxa_reconcile_directory)" || {
        echo "WARN: Inbuxa could not reconcile the Keycloak OIDC directory" >&2
        return 1
    }
    # The service account must exist with Admin before the directory is
    # switched: on an OIDC domain a JIT account from the Keycloak token only
    # gets User, which could not administer the store.
    if ! inbuxa_ensure_seeder_account "${domain_id}"; then
        echo "WARN: Inbuxa could not reconcile the seeder service-account mailbox" >&2
        return 1
    fi
    # The token obtained before the switch stays valid after it (DIR-8).
    if ! inbuxa_reconcile_domain_directory "${domain_id}" "${directory_id}"; then
        echo "WARN: Inbuxa could not reconcile the domain's sign-in directory" >&2
        return 1
    fi
}

inbuxa_account() { # <login> <domainId>; JSON account object or empty
    local login="$1" domain_id="$2" name calls resp
    name="$(printf '%s' "${login%%@*}" | tr '[:upper:]' '[:lower:]')"
    calls="$(jq -nc --arg name "${name}" --arg domain_id "${domain_id}" '[
        ["x:Account/query", {filter: {name: $name, domainId: $domain_id}, limit: 2}, "aq"],
        ["x:Account/get", {"#ids": {resultOf: "aq", name: "x:Account/query", path: "/ids"}, properties: ["name", "domainId", "description", "credentials", "roles"]}, "ag"]
    ]')" || return 1
    resp="$(inbuxa_jmap "${calls}")" || return 1
    inbuxa_response_ok x:Account/get <<<"${resp}" || return 1
    jq -c --arg name "${name}" --arg domain_id "${domain_id}" '
        ([[.[] | select(.[0] == "x:Account/get")][0][1].list[]?
          | select(.name == $name and .domainId == $domain_id)
         ] | .[0]) // empty' <<<"${resp}"
}

# The Keycloak service-account token resolves to
# service-account-inbuxa-seeder@<domain> through the directory's usernameDomain.
# It is created without any password credential and with the Admin role so the
# seeder can administer the store while the domain's directory is OIDC.
inbuxa_ensure_seeder_account() { # <domainId>
    local domain_id="$1" login name account_json account_id role resp
    login="service-account-inbuxa-seeder@${TALOS_CLOUD_DOMAIN}"
    name="service-account-inbuxa-seeder"
    account_json="$(inbuxa_account "${login}" "${domain_id}")" || return 1
    if [ -n "${account_json}" ]; then
        account_id="$(jq -r '.id // empty' <<<"${account_json}")"
        [ -n "${account_id}" ] || return 1
        role="$(jq -r '.roles["@type"] // "User"' <<<"${account_json}")" || return 1
        if [ "${role}" = "Admin" ]; then
            return 0
        fi
        resp="$(inbuxa_jmap "$(jq -nc --arg id "${account_id}" '[
            ["x:Account/set", {update: {($id): {roles: {"@type": "Admin"}}}}, "sr"]
        ]')")" || return 1
        if ! jq -e --arg id "${account_id}" '
            [.[] | select(.[0] == "x:Account/set")][0][1]
            | ((.updated // {}) | has($id)) and ((.notUpdated // {}) | length) == 0' \
            <<<"${resp}" >/dev/null 2>&1; then
            return 1
        fi
        echo "    seeder service account promoted to Admin" >&2
        return 0
    fi
    resp="$(inbuxa_jmap "$(jq -nc --arg name "${name}" --arg domain_id "${domain_id}" '[
        ["x:Account/set", {create: {seeder: {"@type": "User", name: $name, domainId: $domain_id,
            description: "Talos Cloud seeder service account",
            roles: {"@type": "Admin"}}}}, "sc"]
    ]')")" || return 1
    if ! jq -e '
        [.[] | select(.[0] == "x:Account/set")][0][1]
        | ((.created // {}) | has("seeder")) and ((.notCreated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1; then
        return 1
    fi
    echo "    seeder service account created (Admin)" >&2
}

inbuxa_account_id() { # <login> <domainId>
    local account
    account="$(inbuxa_account "$1" "$2")" || return 1
    [ -n "${account}" ] || return 0
    jq -r '.id // empty' <<<"${account}"
}

# The seed creates these two accounts itself; a realm member with the same
# local part would share the server's administrator or sender identity.
inbuxa_reserved_login() { # <name>
    case "$1" in
    admin | no-reply) return 0 ;;
    esac
    return 1
}

# JMAP registry app passwords: the server generates the secret and returns it
# only at creation. The description ends in a fingerprint of the stored secret
# so the seeder can tell whether the value a consumer still holds is the one
# behind an existing credential.
INBUXA_APP_PASSWORD_LABEL_MEMBER="Talos Cloud Nextcloud Mail"
INBUXA_APP_PASSWORD_LABEL_SENDER="Talos Cloud platform sender"

inbuxa_app_password_marker() { # <label> <secret>
    printf '%s %s' "$1" "$(printf '%s' "$2" | sha256sum | cut -c1-12)"
}

inbuxa_app_password_ids() { # <account json> <label>; IDs tagged for label
    jq -r --arg label "$2" '
        ($label + " ") as $prefix
        | (.credentials // {})
        | to_entries[]
        | select((.value["@type"] // "") == "AppPassword")
        | select(((.value.description // "") == $label)
            or ((.value.description // "") | startswith($prefix)))
        | (.value.credentialId // (.key | tonumber))' <<<"$1"
}

inbuxa_app_password_id() { # <account json> <label> <stored secret>; matching ID or empty
    local marker
    [ -n "$3" ] || return 0
    marker="$(inbuxa_app_password_marker "$2" "$3")"
    jq -r --arg marker "${marker}" '
        [ (.credentials // {})
          | to_entries[]
          | select((.value["@type"] // "") == "AppPassword")
          | select((.value.description // "") == $marker)
          | (.value.credentialId // (.key | tonumber)) ]
        | .[0] // empty' <<<"$1"
}

inbuxa_destroy_app_passwords() { # <account id> <credential id...>
    local account_id="$1" resp destroyed
    shift
    [ "$#" -gt 0 ] || return 0
    destroyed="$(printf '%s\n' "$@" | jq -R . | jq -s 'map(select(. != ""))')" || return 1
    [ "$(jq 'length' <<<"${destroyed}")" -gt 0 ] || return 0
    resp="$(inbuxa_jmap "$(jq -nc --arg account "${account_id}" --argjson ids "${destroyed}" '[
        ["x:AppPassword/set", {accountId: $account, destroy: $ids}, "d"]
    ]')")" || return 1
    jq -e 'any(.[]; .[0] == "x:AppPassword/set") and all(.[]; .[0] != "error")
        and ([.[] | select(.[0] == "x:AppPassword/set")][0][1]
             | ((.notDestroyed // {}) | length) == 0)' <<<"${resp}" >/dev/null 2>&1
}

inbuxa_create_app_password() { # <account id> <label>; prints "<credential id>\t<secret>"
    local account_id="$1" label="$2" resp new_id secret marker
    resp="$(inbuxa_jmap "$(jq -nc --arg account "${account_id}" --arg label "${label}" '[
        ["x:AppPassword/set", {accountId: $account, create: {app: {description: $label}}}, "c"]
    ]')")" || return 1
    if ! jq -e '
        [.[] | select(.[0] == "x:AppPassword/set")][0][1]
        | ((.created // {}) | has("app")) and ((.notCreated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1; then
        return 1
    fi
    new_id="$(jq -r '[.[] | select(.[0] == "x:AppPassword/set")][0][1].created.app.id // empty' <<<"${resp}")"
    secret="$(jq -r '[.[] | select(.[0] == "x:AppPassword/set")][0][1].created.app.secret // empty' <<<"${resp}")"
    if [ -z "${new_id}" ] || [ -z "${secret}" ]; then
        return 1
    fi
    marker="$(inbuxa_app_password_marker "${label}" "${secret}")"
    resp="$(inbuxa_jmap "$(jq -nc --arg account "${account_id}" --arg id "${new_id}" --arg marker "${marker}" '[
        ["x:AppPassword/set", {accountId: $account, update: {($id): {description: $marker}}}, "u"]
    ]')")" || {
        inbuxa_destroy_app_passwords "${account_id}" "${new_id}" || true
        return 1
    }
    if ! jq -e --arg id "${new_id}" '
        [.[] | select(.[0] == "x:AppPassword/set")][0][1]
        | ((.updated // {}) | has($id)) and ((.notUpdated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1; then
        inbuxa_destroy_app_passwords "${account_id}" "${new_id}" || true
        return 1
    fi
    printf '%s\t%s\n' "${new_id}" "${secret}"
}

# Realm members of <platform>-admins become Inbuxa Admin accounts; every other
# member becomes User. The Keycloak Admin API holds the authoritative list (the
# usernames are the full addresses the accounts match on).
inbuxa_admin_logins() {
    local group="${PLATFORM_NAME:-talos-cloud}-admins" gid groups
    if [ -z "${KADMIN_TOKEN:-}" ]; then
        echo "the Keycloak admin token is unavailable" >&2
        return 1
    fi
    if ! declare -F kc >/dev/null 2>&1 || ! declare -F kc_all >/dev/null 2>&1; then
        echo "the Keycloak admin API helpers are unavailable" >&2
        return 1
    fi
    # The admin token lives 60s; mint a fresh one for this read.
    KADMIN_TOKEN="$(kadmin_token)"
    if [ -z "${KADMIN_TOKEN:-}" ]; then
        echo "the Keycloak admin token is unavailable" >&2
        return 1
    fi
    if ! groups="$(kc_all "${KADMIN}/groups")"; then
        echo "listing Keycloak groups failed" >&2
        return 1
    fi
    gid="$(jq -r --arg name "${group}" '[.[] | select(.name == $name)][0].id // empty' <<<"${groups}" 2>/dev/null)" || {
        echo "listing Keycloak groups failed" >&2
        return 1
    }
    if [ -z "${gid}" ]; then
        echo "Keycloak group ${group} was not found" >&2
        return 1
    fi
    if ! kc_all "${KADMIN}/groups/${gid}/members" |
        jq -r '.[] | .username // empty' 2>/dev/null; then
        echo "reading members of ${group} failed" >&2
        return 1
    fi
}

# Patches only `roles`: credentials and the app-password markers the member
# reconcile owns stay untouched.
inbuxa_reconcile_account_role() { # <account json> <role>
    local account_json="$1" desired="$2" account_id current resp
    account_id="$(jq -r '.id // empty' <<<"${account_json}")" || return 1
    [ -n "${account_id}" ] || return 1
    current="$(jq -r '.roles["@type"] // "User"' <<<"${account_json}")" || return 1
    if [ "${current}" = "${desired}" ]; then
        return 0
    fi
    resp="$(inbuxa_jmap "$(jq -nc --arg id "${account_id}" --arg role "${desired}" '[
        ["x:Account/set", {update: {($id): {roles: {"@type": $role}}}}, "r"]
    ]')")" || return 1
    jq -e --arg id "${account_id}" '
        [.[] | select(.[0] == "x:Account/set")][0][1]
        | ((.updated // {}) | has($id)) and ((.notUpdated // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1
}

inbuxa_ensure_accounts() {
    local domain_id domain_directory_id resp calls login user_id name password pwfile account_json
    local role admin_logins roles_ok=yes
    if ! inbuxa_has_credentials; then
        echo "WARN: Inbuxa credentials are missing; mailboxes not provisioned yet" >&2
        return 1
    fi
    INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)" || return 1
    domain_id="$(inbuxa_domain_id)" || return 1
    if [ -z "${domain_id}" ]; then
        echo "WARN: Inbuxa has no ${TALOS_CLOUD_DOMAIN} domain yet; mailboxes not provisioned" >&2
        return 1
    fi
    admin_logins=""
    if ! admin_logins="$(inbuxa_admin_logins)"; then
        echo "WARN: could not read ${PLATFORM_NAME:-talos-cloud}-admins from Keycloak; Inbuxa roles left unchanged, new mailboxes get User" >&2
        roles_ok=no
    fi
    domain_directory_id="$(inbuxa_domain_directory_id "${domain_id}")" || return 1
    pwfile="$(mktemp)"
    while IFS=$'\t' read -r login user_id; do
        [ -n "${login}" ] || continue
        [ -n "${user_id}" ] || { echo "WARN: ${login} has no Keycloak user id; mailbox skipped" >&2; rm -f "${pwfile}"; return 1; }
        name="$(printf '%s' "${login%%@*}" | tr '[:upper:]' '[:lower:]')"
        [ -n "${name}" ] || continue
        if inbuxa_reserved_login "${name}"; then
            echo "WARN: ${name}@${TALOS_CLOUD_DOMAIN} collides with the server's own account; skipped" >&2
            continue
        fi
        if [ "${roles_ok}" = yes ] && grep -Fxiq -- "${login}" <<<"${admin_logins}"; then
            role="Admin"
        else
            role="User"
        fi
        account_json="$(inbuxa_account "${login}" "${domain_id}")" || { rm -f "${pwfile}"; return 1; }
        if [ -n "${account_json}" ]; then
            if [ "${roles_ok}" = yes ] &&
                ! inbuxa_reconcile_account_role "${account_json}" "${role}"; then
                echo "WARN: could not reconcile the Inbuxa role for ${login}" >&2
                rm -f "${pwfile}"
                return 1
            fi
            continue
        fi
        if [ -n "${domain_directory_id}" ]; then
            # Inbuxa refuses password credentials on an external (OIDC)
            # directory (DIR-13); the app password is the member's credential.
            calls="$(jq -nc --arg name "${name}" --arg domain_id "${domain_id}" --arg role "${role}" '[
                ["x:Account/set", {create: {a: {"@type": "User", name: $name, domainId: $domain_id,
                    description: "Talos Cloud member mailbox", roles: {"@type": $role}}}}, "c"]
            ]')" || { rm -f "${pwfile}"; return 1; }
        else
            # The primary password is random and never handed out: the member's
            # Nextcloud Mail account authenticates with the app password instead.
            password="$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')" ||
                { rm -f "${pwfile}"; return 1; }
            (umask 077 && printf '%s' "${password}" > "${pwfile}")
            calls="$(jq -nc --arg name "${name}" --arg domain_id "${domain_id}" --arg role "${role}" --rawfile pw "${pwfile}" '[
                ["x:Account/set", {create: {a: {"@type": "User", name: $name, domainId: $domain_id,
                    description: "Talos Cloud member mailbox",
                    credentials: {"0": {"@type": "Password", secret: $pw}}, roles: {"@type": $role}}}}, "c"]
            ]')" || { rm -f "${pwfile}"; return 1; }
        fi
        if ! resp="$(inbuxa_jmap "${calls}")"; then
            rm -f "${pwfile}"
            return 1
        fi
        if ! jq -e '[.[] | select(.[0] == "x:Account/set")][0][1] | ((.created // {}) | length) > 0' \
            <<<"${resp}" >/dev/null 2>&1; then
            echo "WARN: Inbuxa did not create ${name}@${TALOS_CLOUD_DOMAIN}: $(jq -r '[.[] | select(.[0] == "x:Account/set")][0][1].notCreated // empty | tostring | .[0:300]' <<<"${resp}" 2>/dev/null)" >&2
            rm -f "${pwfile}"
            return 1
        fi
        echo "    mailbox ${name}@${TALOS_CLOUD_DOMAIN}"
    done < <(jq -r '.[]? | [.username // empty, .id // empty] | @tsv' <<<"${users_json:-[]}")
    rm -f "${pwfile}"
}

inbuxa_delete_account() { # <login>
    local login="$1" name domain_id account_id resp
    inbuxa_available || return 0
    name="$(printf '%s' "${login%%@*}" | tr '[:upper:]' '[:lower:]')"
    if inbuxa_reserved_login "${name}"; then
        echo "WARN: refusing to delete the server's own ${name} account" >&2
        return 0
    fi
    INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)" || return 1
    domain_id="$(inbuxa_domain_id)" || return 1
    [ -n "${domain_id}" ] || return 0
    account_id="$(inbuxa_account_id "${login}" "${domain_id}")" || return 1
    [ -n "${account_id}" ] || return 0
    resp="$(inbuxa_jmap "$(jq -nc --arg id "${account_id}" '[["x:Account/set", {destroy: [$id]}, "d"]]')")" || return 1
    jq -e '[.[] | select(.[0] == "x:Account/set")][0][1] | ((.notDestroyed // {}) | length) == 0' \
        <<<"${resp}" >/dev/null 2>&1
}

# Writes the platform sender transport Secret the senders read. Returns 0 and
# sets SITES_MAIL_CHANGED=yes when it changed, so the caller rolls the pods.
# It also drops any residual Argo CD tracking metadata: the Secret is outside
# the GitOps tree so a sync can neither revert nor prune it once orphaned.
reconcile_sites_mail_secret() { # <host> <port> <secure> <user> <password>
    local host="$1" port="$2" secure="$3" user="$4" password="$5"
    local exists=no prev_host="" prev_port="" prev_secure="" prev_user="" prev_password=""
    local previous now
    SITES_MAIL_CHANGED=no
    if secret_present_or_fail sites-mail; then
        exists=yes
        prev_host="$(secret_value_or_fail sites-mail host)" || return 1
        prev_port="$(secret_value_or_fail sites-mail port)" || return 1
        prev_secure="$(secret_value_or_fail sites-mail secure)" || return 1
        prev_user="$(secret_value_or_fail sites-mail user)" || return 1
        prev_password="$(secret_value_or_fail sites-mail password)" || return 1
        local secret_json argo_tracked
        secret_json="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get secret sites-mail -o json 2>/dev/null)" || return 1
        argo_tracked="$(jq -r '
            ((.metadata.labels["app.kubernetes.io/instance"] // "") != "")
            or ((.metadata.labels["argocd.argoproj.io/instance"] // "") != "")
            or ((.metadata.annotations["argocd.argoproj.io/tracking-id"] // "") != "")
        ' <<<"${secret_json}")" || return 1
        if [ "${argo_tracked}" = true ]; then
            "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" label secret sites-mail \
                argocd.argoproj.io/instance- app.kubernetes.io/instance- >/dev/null || return 1
            "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" annotate secret sites-mail \
                argocd.argoproj.io/tracking-id- >/dev/null || return 1
            secret_json="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get secret sites-mail -o json 2>/dev/null)" || return 1
            if ! jq -e '
                ((.metadata.labels["app.kubernetes.io/instance"] // "") == "")
                and ((.metadata.labels["argocd.argoproj.io/instance"] // "") == "")
                and ((.metadata.annotations["argocd.argoproj.io/tracking-id"] // "") == "")
            ' <<<"${secret_json}" >/dev/null 2>&1; then
                echo "WARN: sites-mail still carries Argo tracking metadata" >&2
                return 1
            fi
        fi
    fi
    previous="$(printf '%s\n%s\n%s\n%s\n%s' \
        "${prev_host}" "${prev_port}" "${prev_secure}" "${prev_user}" "${prev_password}")"
    now="$(printf '%s\n%s\n%s\n%s\n%s' "${host}" "${port}" "${secure}" "${user}" "${password}")"
    if [ "${exists}" = yes ] && [ "${previous}" = "${now}" ]; then
        return 0
    fi
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" create secret generic sites-mail \
        --from-literal=host="${host}" \
        --from-literal=port="${port}" \
        --from-literal=secure="${secure}" \
        --from-literal=user="${user}" \
        --from-literal=password="${password}" \
        --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null || return 1
    SITES_MAIL_CHANGED=yes
}

# Rolls one consumer only while the Secret's hash differs from the hash that
# last rolled it successfully, so a failed rollout retries next pass.
restart_sender_workload() { # <workload> <hash>
    local workload="$1" hash="$2" applied
    if ! deployment_present_or_fail "${workload}"; then
        return 0
    fi
    applied="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get secret sites-mail \
        -o jsonpath="{.metadata.annotations.talos-cloud-sender-roll-${workload}}" 2>/dev/null || true)"
    if [ "${applied}" = "${hash}" ]; then
        return 0
    fi
    restart_workload "${workload}" || return 1
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" annotate secret sites-mail \
        "talos-cloud-sender-roll-${workload}=${hash}" --overwrite >/dev/null || return 1
}

# Updates the live realm's smtpServer over the Keycloak Admin API, because the
# realm import only runs for a realm that does not exist yet.
keycloak_reconcile_smtp_password() { # <password>
    local password="$1" token realm_url realm_json desired_json current_json body_file status
    token="$(kadmin_token)" || return 1
    [ -n "${token}" ] || return 1
    realm_url="${AUTH_ORIGIN}/admin/realms/${REALM}"
    realm_json="$(curl -fsS --max-time 20 -H "Authorization: Bearer ${token}" \
        "${realm_url}" 2>/dev/null)" || return 1
    current_json="$(jq -S -c '.smtpServer // {}' <<<"${realm_json}")" || return 1
    # Only the password is the seeder's: keep any other smtpServer keys the
    # realm already carries and fill the defaults only when they are absent.
    desired_json="$(jq -S -c --arg host "mail.${TALOS_CLOUD_DOMAIN}" \
        --arg from "no-reply@${TALOS_CLOUD_DOMAIN}" --arg password "${password}" '
        . + {
            host: (.host // $host), port: (.port // "465"),
            from: (.from // $from), fromDisplayName: (.fromDisplayName // "Talos Cloud"),
            ssl: (.ssl // "true"), starttls: (.starttls // "false"),
            auth: (.auth // "true"), user: (.user // $from), password: $password
        }' <<<"${current_json}")" || return 1
    if [ "${current_json}" = "${desired_json}" ]; then
        return 0
    fi
    body_file="$(mktemp)"
    if ! jq --argjson smtp "${desired_json}" '.smtpServer = $smtp' <<<"${realm_json}" > "${body_file}"; then
        rm -f "${body_file}"
        return 1
    fi
    status="$(curl -sS --max-time 20 -o /dev/null -w '%{http_code}' -X PUT \
        -H "Authorization: Bearer ${token}" -H 'Content-Type: application/json' \
        --data-binary "@${body_file}" "${realm_url}" 2>/dev/null || true)"
    rm -f "${body_file}"
    [[ "${status}" == 2?? ]]
}

# The platform's no-reply sender uses one Inbuxa app password everywhere:
# Sites reads sites-mail, Forgejo gets GITEA__mailer__PASSWD from it and
# Nextcloud reads it as TALOS_CLOUD_SMTP_PASSWORD_FILE; Keycloak receives it through its
# Admin API. The app password is rotated when sites-mail cannot be verified
# against the credential's description marker, and stale ones are removed only
# once every sender has the new value.
inbuxa_reconcile_sender() {
    local host port secure user password sender_ok=yes sender_hash
    local domain_id account_json account_id label stored current rotated=no
    local create_out new_id new_secret keep stale_id workload
    if inbuxa_available; then
        INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)" || return 1
        domain_id="$(inbuxa_domain_id)" || return 1
        if [ -z "${domain_id}" ]; then
            echo "WARN: Inbuxa has no ${TALOS_CLOUD_DOMAIN} domain yet; sender not reconciled" >&2
            return 1
        fi
        account_json="$(inbuxa_account "no-reply@${TALOS_CLOUD_DOMAIN}" "${domain_id}")" || return 1
        if [ -z "${account_json}" ]; then
            echo "WARN: Inbuxa has no no-reply@${TALOS_CLOUD_DOMAIN} sender account" >&2
            return 1
        fi
        account_id="$(jq -r '.id // empty' <<<"${account_json}")"
        [ -n "${account_id}" ] || return 1
        label="${INBUXA_APP_PASSWORD_LABEL_SENDER}"
        if secret_present_or_fail sites-mail; then
            stored="$(secret_value_or_fail sites-mail password)" || return 1
        else
            stored=""
        fi
        current="$(inbuxa_app_password_id "${account_json}" "${label}" "${stored}")" || return 1
        if [ -z "${current}" ]; then
            if ! create_out="$(inbuxa_create_app_password "${account_id}" "${label}")"; then
                echo "WARN: could not create the Inbuxa sender app password" >&2
                return 1
            fi
            new_id="${create_out%%$'\t'*}"
            new_secret="${create_out#*$'\t'}"
            password="${new_secret}"
            rotated=yes
        else
            password="${stored}"
        fi
        host="mail.${TALOS_CLOUD_DOMAIN}"
        port="465"
        secure="true"
        user="no-reply@${TALOS_CLOUD_DOMAIN}"
        if ! reconcile_sites_mail_secret "${host}" "${port}" "${secure}" "${user}" "${password}"; then
            if [ "${rotated}" = yes ]; then
                inbuxa_destroy_app_passwords "${account_id}" "${new_id}" || true
            fi
            return 1
        fi
        if ! keycloak_reconcile_smtp_password "${password}"; then
            echo "WARN: the Keycloak realm mail transport could not be updated; will retry next run" >&2
            sender_ok=no
        fi
        sender_hash="$(printf '%s\n%s\n%s\n%s\n%s' \
            "${host}" "${port}" "${secure}" "${user}" "${password}" | sha256sum | cut -c1-16)"
        for workload in sites sites-importer forgejo nextcloud; do
            if ! restart_sender_workload "${workload}" "${sender_hash}"; then
                echo "WARN: ${workload} did not roll with the new sender credential; will retry next run" >&2
                sender_ok=no
            fi
        done
        if [ "${sender_ok}" = yes ]; then
            account_json="$(inbuxa_account "no-reply@${TALOS_CLOUD_DOMAIN}" "${domain_id}")" || account_json=""
            keep=""
            if [ -n "${account_json}" ]; then
                keep="$(inbuxa_app_password_id "${account_json}" "${label}" "${password}")" || keep=""
            fi
            if [ -n "${keep}" ]; then
                while IFS= read -r stale_id; do
                    [ -n "${stale_id}" ] || continue
                    [ "${stale_id}" = "${keep}" ] && continue
                    inbuxa_destroy_app_passwords "${account_id}" "${stale_id}" ||
                        echo "WARN: could not remove a stale sender app password (${stale_id})" >&2
                done < <(inbuxa_app_password_ids "${account_json}" "${label}")
            fi
        fi
        if [ "${rotated}" = yes ]; then
            echo "    sender  ${user} (app password rotated)"
        else
            echo "    sender  ${user}"
        fi
    else
        if smtp4dev_available; then
            host="smtp4dev"
            port="1025"
            secure="false"
            user=""
            password=""
            echo "    sender  smtp4dev (no authentication)"
        else
            host=""
            port="1025"
            secure="false"
            user=""
            password=""
            echo "    sender  none"
        fi
        if ! reconcile_sites_mail_secret "${host}" "${port}" "${secure}" "${user}" "${password}"; then
            echo "WARN: could not reconcile the sites-mail secret" >&2
            return 1
        fi
        if [ "${SITES_MAIL_CHANGED}" = yes ]; then
            for workload in sites sites-importer; do
                if deployment_present_or_fail "${workload}"; then
                    if ! restart_workload "${workload}"; then
                        echo "WARN: ${workload} did not roll with the mail transport" >&2
                    fi
                fi
            done
        fi
    fi
}

# Who a Forgejo token actually belongs to; a cached token may belong to an
# earlier administrator than the one this pass would mint a fresh token as.
forgejo_token_owner() { # <token>
    local token="$1" login
    [ -n "${token}" ] || return 1
    login="$(curl -sS --max-time 15 -H "Authorization: token ${token}" \
        "${FORGEJO_URL}/api/v1/user" 2>/dev/null | jq -r '.login // empty' 2>/dev/null)" || return 1
    [ -n "${login}" ] || return 1
    printf '%s\n' "${login}"
}


# Runs a script inside the Keycloak pod with kcadm already authenticated. The
# script arrives on stdin, which keeps the pod-side variables free of escaping.
keycloak_script() {
    {
        printf '%s\n' \
            'export HOME=/tmp' \
            'K=/opt/keycloak/bin/kcadm.sh' \
            '$K config credentials --server http://localhost:8080 --realm master \' \
            '    --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 \' \
            '  || $K config credentials --server http://localhost:8080 --realm master \' \
            '    --user "$SEED_MASTER_USER" --password "$SEED_MASTER_PASS" >/dev/null 2>&1 \' \
            '  || { echo "cannot authenticate to keycloak" >&2; exit 1; }'
        cat
    } | "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i deployment/keycloak -- \
        env REALM="${REALM}" \
        SEED_MASTER_USER="${KEYCLOAK_ADMIN_USERNAME}" \
        SEED_MASTER_PASS="${seed_master_pass:-${KEYCLOAK_ADMIN_PASSWORD}}" \
        "$@" bash -s
}

# --- one seed at a time -----------------------------------------------------
#
# `make seed` on a workstation and the CronJob are the same script and may run
# at once. Each mints the forge tokens and writes the secret, so two runs never
# agree on what the other wrote: the secret changes and the sites deployment
# restarts on every pass, dropping every portal session. A Lease serialises
# them: the holder does the work, the other leaves it alone.
#
# The lease is `lease-lock.sh`, shared with backup and restore: one
# implementation of an expiring lock, not three that drift apart.
LEASE_NAME="platform-lock"
LEASE_LABEL="seed"
LEASE_SECONDS="${SEED_LOCK_SECONDS:-900}"
# A workstation run waits for the holder. The CronJob cannot — its job has a
# 600s deadline — so it leaves the pass to the run that holds the lock.
if [ -n "${KUBERNETES_SERVICE_HOST:-}" ]; then
    LEASE_WAIT_SECONDS="${SEED_LOCK_WAIT_SECONDS:-0}"
else
    LEASE_WAIT_SECONDS="${SEED_LOCK_WAIT_SECONDS:-600}"
fi
# shellcheck source=src/scripts/lease-lock.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lease-lock.sh"
lease_lock_init

# One EXIT trap, because a second one replaces the first: the sites step
# assigns its temporary directory here instead of trapping it again.
SEED_WORK=""
seed_cleanup() {
    if [ "${sites_sync_paused:-no}" = yes ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment sites-sync --type merge \
            -p '{"spec":{"replicas":1}}' >/dev/null 2>&1 || true
    fi
    if [ -n "${SEED_WORK}" ]; then rm -rf "${SEED_WORK}"; fi
    if declare -F release_deletion_lock >/dev/null 2>&1; then release_deletion_lock; fi
    lease_lock_cleanup
}

echo "==> Seeding the platform"

# Before the first read: a second run must not read the realm or mint a token
# while this one is between the read and the write.
trap seed_cleanup EXIT
if ! lease_lock_acquire; then
    echo "==> another run holds the platform lock; leaving this pass to it"
    exit 0
fi

# Runs one gateway administration call inside the gateway pod: the pod holds
# the bearer token and the gateway is the only caller of the admin API.
gateway_admin() { # <endpoint> [json-body]
    local endpoint="$1" payload="${2:-{\}}"
    printf '%s' "${payload}" | "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" \
        exec -i deployment/s3-gateway -- node /app/admin-cli.js "${endpoint}"
}

gateway_list() { # <endpoint>
    local page
    page="$(gateway_admin "$1" '{}' 2>/dev/null)" || return 1
    jq -e 'type == "array"' >/dev/null <<<"${page}" 2>/dev/null || return 1
    printf '%s\n' "${page}"
}

gateway_list_buckets() { gateway_list ListBuckets; }
gateway_list_keys() { gateway_list ListKeysInfo; }

gateway_bucket_exists() { # <global-alias>
    gateway_admin GetBucketInfo "$(jq -nc --arg b "$1" '{globalAlias: $b}')" >/dev/null 2>&1
}

# --- the gateway administration token ----------------------------------------
#
# The gateway and the storage service share one bearer for the gateway's
# administration API. The seed mints it once into the Secret both read, and
# rolls them when it changes; a first apply knows no secret yet, so this is
# also the step that wakes the gateway from its token-less boot.
echo "==> Storage gateway administration token"
gateway_secret="s3-gateway"
if secret_present_or_fail "${gateway_secret}"; then
    gateway_admin_token="$(secret_value "${gateway_secret}" admin-token)"
else
    gateway_admin_token=""
fi
previous_gateway_token="${gateway_admin_token}"
gateway_admin_token="${gateway_admin_token:-$(openssl rand -hex 32)}"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic "${gateway_secret}" \
    --from-literal=admin-token="${gateway_admin_token}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
if [ -z "${previous_gateway_token}" ]; then
    echo "    secret  ${gateway_secret}"
else
    echo "    current ${gateway_secret}"
fi
gateway_token_hash="$(printf '%s' "${gateway_admin_token}" | sha256sum | cut -c1-16)"
for workload in s3-gateway sites-storage; do
    if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "${workload}" >/dev/null 2>&1; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment "${workload}" --type merge -p \
            "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-gateway-token-hash\":\"${gateway_token_hash}\"}}}}}" >/dev/null
    fi
done
if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment s3-gateway >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/s3-gateway --timeout=180s >/dev/null
fi

# --- 1. the OIDC source must exist before accounts can be bound to it ---------
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/forgejo --timeout=300s >/dev/null
# The source is named after the organisation, so it is found by type: there is
# one identity provider.
SOURCE_ID="$(forgejo admin auth list 2>/dev/null | awk '$3 == "OAuth2" {print $1; exit}')"
if [ -z "${SOURCE_ID}" ]; then
    fail "the keycloak login source is not registered; run 'make apply' first"
fi

# --- 2. an admin token, from the realm admin when it exists -----------------
#
# The platform administrator is the forge's instance administrator: the org it
# belongs to maps to that flag through the OIDC source. A cluster with no such
# admin (or one left behind by an earlier layout) borrows another admin, and only
# when there is none at all does the seed create one for the run.
admin_users="$(forgejo admin user list 2>/dev/null | awk 'NR>1 && $5 == "true" {print $2}')"
token_user=""
created_bootstrap=0
if grep -qx "$(forge_login "${KEYCLOAK_REALM_ADMIN_USERNAME}")" <<<"${admin_users}"; then
    token_user="$(forge_login "${KEYCLOAK_REALM_ADMIN_USERNAME}")"
elif [ -n "${admin_users}" ]; then
    token_user="$(head -n1 <<<"${admin_users}")"
else
    forgejo admin user create --username "${OPS_USER}" --admin --random-password \
        --must-change-password=false --email "${OPS_USER}@${TALOS_CLOUD_DOMAIN}" >/dev/null 2>&1 || true
    token_user="${OPS_USER}"
    created_bootstrap=1
fi
TOKEN=""
# The sites app already holds a token from an earlier run, and it keeps working:
# minting a fresh one every minute would leave a trail on the admin account.
# Three roles, three tokens: seeding writes, the controller reads refs, and the
# server publishes what the CMS edits. A scheme marker keeps an older secret — one
# token for everything — from being reused after an upgrade.
TOKEN_SCHEME="3"
token_store="$(secret_value sites-sync token-scheme)"
mint_token() { # <secret key> <scopes> <name>
    if [ "${token_store}" = "${TOKEN_SCHEME}" ]; then
        local stored
        stored="$(secret_value sites-sync "$1")"
        # Reuse without asking: a check from inside the seeder pod fails on the
        # platform CA, and a fresh token on every run restarts both deployments.
        if [ -n "${stored}" ]; then
            printf '%s' "${stored}"
            return
        fi
    fi
    forgejo admin user generate-access-token --username "${token_user}" \
        --token-name "$3-$(date +%s)" --scopes "$2" --raw 2>/dev/null
}
TOKEN="$(mint_token seed-token all seed)" || TOKEN=""
READ_TOKEN="$(mint_token token read:repository,read:user sites-read)" || READ_TOKEN=""
FORGE_TOKEN="$(mint_token forge-token write:repository,read:organization,read:user sites-forge)" || FORGE_TOKEN=""
[ -n "${TOKEN}" ] || fail "could not mint an API token"
[ -n "${READ_TOKEN}" ] || fail "could not mint the sites read token"
[ -n "${FORGE_TOKEN}" ] || fail "could not mint the sites forge token"

# Resolve the account that actually owns each cached token before protecting
# anyone from removal; a reused token can outlive the administrator selection.
cached_token_owners=""
for token_value in "${TOKEN}" "${READ_TOKEN}" "${FORGE_TOKEN}"; do
    if ! token_owner="$(forgejo_token_owner "${token_value}")"; then
        fail "could not resolve the owner of a cached Forgejo token; refusing to continue"
    fi
    cached_token_owners="${cached_token_owners}"$'\n'"${token_owner}"
done
cached_token_owners="$(printf '%s\n' "${cached_token_owners}" | sed '/^$/d' | sort -u)"
[ -n "${cached_token_owners}" ] ||
    fail "could not resolve the cached seeder token owners; refusing to continue"


# --- 2b. sign-up requests ----------------------------------------------------
#
# A person signs up on the portal, which queues the request on the volume both
# pods mount. The account is created here, with the master credential the seed
# already holds — the portal administers nothing. The request is the reservation:
# its address is what the person was shown, and a failure is reported as one.
signup_dir="${SIGNUP_DIR:-}"
mark_request() {
    local file="$1" status="$2" reason="${3:-}" email ns token reservation holder rtoken
    jq --arg s "$status" --arg r "$reason" \
        '.status = $s | .reason = (if $r == "" then null else $r end) | del(.secret, .name, .email, .recovery, .termsVersion, .termsAt)' \
        "$file" > "${file}.tmp" && mv "${file}.tmp" "$file" && chmod 600 "$file" || return 1
    if [ "${status}" = failed ] && [ -n "${signup_dir:-}" ]; then
        email="${file##*/}"
        email="${email%.json}"
        ns="$(printf '%s' "${email%%@*}" | tr '[:upper:]' '[:lower:]' |
            sed -E 's/[^a-z0-9]+/-/g; s/^-|-$//g')"
        token="$(jq -r '.namespaceToken // empty' "$file" 2>/dev/null || true)"
        if [ -n "${token}" ]; then
            for reservation in "${signup_dir}/requests/.slug-${ns}" \
                "${signup_dir}/requests/.slug-${ns}".*; do
                [ -e "${reservation}" ] || continue
                holder=""
                rtoken=""
                {
                    IFS= read -r holder || true
                    IFS= read -r rtoken || true
                } < "${reservation}"
                if [ "${holder}" = "${email}" ] && [ "${rtoken}" = "${token}" ]; then
                    rm -f -- "${reservation}" || true
                fi
            done
        fi
    fi
}

# Where the portal and the seeder keep terms-acceptance proofs, on the same
# volume as the signup and deletion folders.
acceptances_dir() {
    local base="${ACCEPTANCE_DIR:-}"
    if [ -z "${base}" ]; then
        if [ -n "${signup_dir:-}" ]; then
            base="$(dirname "${signup_dir}")"
        elif [ -n "${deletion_dir:-}" ]; then
            base="$(dirname "${deletion_dir}")"
        else
            base="/data"
        fi
        base="${base%/}/acceptances"
    fi
    printf '%s' "${base%/}"
}

acceptance_key() { # <login>
    printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

acceptance_file_path() { # <login>
    printf '%s/%s.json' "$(acceptances_dir)" "$(acceptance_key "$1")"
}

acceptance_file_path_hash() { # <login-hash>
    printf '%s/%s.json' "$(acceptances_dir)" "$1"
}

# Former recovery addresses recorded when a member changes their address.
emails_dir() {
    local base="${EMAIL_HISTORY_DIR:-}"
    if [ -z "${base}" ]; then
        if [ -n "${signup_dir:-}" ]; then
            base="$(dirname "${signup_dir}")"
        elif [ -n "${deletion_dir:-}" ]; then
            base="$(dirname "${deletion_dir}")"
        else
            base="/data"
        fi
        base="${base%/}/emails"
    fi
    printf '%s' "${base%/}"
}

emails_file_path() { # <login>
    printf '%s/%s.json' "$(emails_dir)" "$(acceptance_key "$1")"
}

emails_file_path_hash() { # <login-hash>
    printf '%s/%s.json' "$(emails_dir)" "$1"
}

record_history_email() { # <login> <email>; retains an address for erasure retries
    local login="$1" email="$2" dir file
    dir="$(emails_dir)"
    mkdir -p "${dir}" || return 1
    chmod 700 "${dir}" || return 1
    file="$(emails_file_path "${login}")"
    if [ -f "${file}" ] && grep -Fqx "${email}" "${file}" 2>/dev/null; then
        return 0
    fi
    printf '%s\n' "${email}" >> "${file}" || return 1
    chmod 600 "${file}" || return 1
}

canonical_email_hash() { # <address>
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' |
        sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | sha256sum | cut -d' ' -f1
}

address_hashes_json() { # <login>; login + retained addresses as JSON array
    local login="$1" history_file history_content item item_hash hashes
    hashes="\"$(canonical_email_hash "${login}")\""
    history_file="$(emails_file_path "${login}")"
    if [ -f "${history_file}" ]; then
        if ! history_content="$(cat "${history_file}" 2>/dev/null)"; then
            return 1
        fi
        while IFS= read -r item; do
            [ -n "${item}" ] || continue
            if ! [[ "${item}" =~ ^[^[:space:]]+@[^[:space:]]+$ ]]; then
                echo "WARN: malformed address history line for ${login}" >&2
                return 1
            fi
            item_hash="$(canonical_email_hash "${item}")"
            hashes="${hashes}, \"${item_hash}\""
        done <<<"${history_content}"
    fi
    printf '[%s]' "${hashes}"
}

keycloak_enable_user() { # <login>; enables only after acceptance is durable
    local result
    result="$(keycloak_script SEED_USER="$1" <<'EOS'
uid="$($K get users -r "${REALM}" -q username="$SEED_USER" --fields id --format csv --noquotes 2>/dev/null)" || exit 1
[ -n "$uid" ] || exit 1
$K update "users/$uid" -r "${REALM}" -s enabled=true >/dev/null || exit 1
echo enabled
EOS
    )" || return 1
    [ "$(printf '%s\n' "${result}" | grep -E '^enabled$' | tail -n1)" = enabled ]
}



# Writes the acceptance proof for a signup request. A later acceptance through
# /account/terms is the newer proof and is never rolled back. Returns non-zero
# so the caller can leave the request `creating` and retry on the next pass.
persist_acceptance() { # <request-file> <login>
    local request_file="$1" login="$2" terms_version terms_at accept_dir target tmp
    terms_version="$(jq -r '.termsVersion // "unknown"' "${request_file}")" || return 1
    terms_at="$(jq -r '.termsAt // .at // empty' "${request_file}")" || return 1
    accept_dir="$(acceptances_dir)"
    mkdir -p "${accept_dir}" || return 1
    chmod 700 "${accept_dir}" || return 1
    target="$(acceptance_file_path "${login}")"
    if [ -f "${target}" ] && jq -e '.termsVersion | type == "string"' "${target}" >/dev/null 2>&1; then
        return 0
    fi
    tmp="$(mktemp "$(dirname "${target}")/$(basename "${target}").tmp.XXXXXX")" || return 1
    if ! jq -n --arg l "${login}" --arg v "${terms_version}" --arg a "${terms_at}" \
        '{login: $l, termsVersion: $v, acceptedAt: $a}' > "${tmp}"; then
        rm -f "${tmp}"
        return 1
    fi
    chmod 600 "${tmp}" || { rm -f "${tmp}"; return 1; }
    # Create-if-absent: a concurrent /account/terms write wins, never the
    # older signup proof written over a newer one.
    if ! ln "${tmp}" "${target}" 2>/dev/null; then
        rm -f "${tmp}"
        if jq -e '.termsVersion | type == "string"' "${target}" >/dev/null 2>&1; then
            return 0
        fi
        return 1
    fi
    rm -f "${tmp}"
}

if [ -n "${signup_dir}" ] && [ -d "${signup_dir}/requests" ]; then
    echo "==> Sign-up requests"
    for request_file in "${signup_dir}"/requests/*.json; do
        [ -e "${request_file}" ] || continue
        [ "$(jq -r '.status // "creating"' "${request_file}")" = "creating" ] || continue

        request_email="$(jq -r '.email' "${request_file}")"
        request_name="$(jq -r '.name' "${request_file}")"
        data_b64="$(jq -r '.secret.data // empty' "${request_file}")"
        iv_b64="$(jq -r '.secret.iv // empty' "${request_file}")"
        if [ -z "${data_b64}" ] || [ -z "${iv_b64}" ] || [ -z "${SIGNUP_KEY:-}" ]; then
            echo "    failed  ${request_email}: the request cannot be opened" >&2
            mark_request "${request_file}" failed unavailable
            continue
        fi

        key_hex="$(printf '%s' "${SIGNUP_KEY}" | sha256sum | cut -d' ' -f1)"
        iv_hex="$(printf '%s' "${iv_b64}" | base64 -d | od -An -tx1 | tr -d ' \n')"
        request_pass="$(printf '%s' "${data_b64}" | base64 -d |
            openssl enc -d -aes-256-cbc -K "${key_hex}" -iv "${iv_hex}" 2>/dev/null)" || request_pass=""
        if [ -z "${request_pass}" ]; then
            echo "    failed  ${request_email}: the request cannot be opened" >&2
            mark_request "${request_file}" failed unavailable
            continue
        fi

        # The realm's username is the address Talos Cloud issues; its `email` is the
        # person's own, which is where a password reset is sent.
        request_recovery="$(jq -r '.recovery // empty' "${request_file}")"
        if [ -z "${request_recovery}" ]; then
            echo "    failed  ${request_email}: the request names no recovery address" >&2
            mark_request "${request_file}" failed recovery
            continue
        fi

        # An external provider verified the recovery address on the portal, so
        # the account also gets that identity linked for signing in through it.
        request_idp="$(jq -r '.identity.provider // empty' "${request_file}")"
        request_idp_sub="$(jq -r '.identity.sub // empty' "${request_file}")"
        request_idp_email="$(jq -r '.identity.email // empty' "${request_file}")"
        if [ -n "${request_idp}" ]; then
            if ! [[ "${request_idp}" =~ ^[a-z0-9-]{1,32}$ ]] ||
                ! [[ "${request_idp_sub}" =~ ^[A-Za-z0-9._~:@=+-]{1,255}$ ]] ||
                [ "${request_idp_email}" != "${request_recovery}" ]; then
                echo "    failed  ${request_email}: the request's identity is not valid" >&2
                mark_request "${request_file}" failed identity
                continue
            fi
        fi

        # The proof stored on the realm user ties a resumed half-provisioned
        # account to this exact request; no other account can present it.
        request_since="$(jq -r '.at // .termsAt // empty' "${request_file}" 2>/dev/null || true)"
        if [ -z "${request_since}" ]; then
            request_since="$(stat -c %Y "${request_file}" 2>/dev/null || true)"
        fi
        request_proof="$(printf '%s|%s' "${request_email}" "${request_since}" | sha256sum | cut -d' ' -f1)"

        result="$(keycloak_script SEED_USER="${request_email}" SEED_EMAIL="${request_recovery}" \
            SEED_PASS="${request_pass}" SEED_NAME="${request_name}" \
            SEED_GROUPS="${SIGNUP_GROUP:-${REALM}-users}" SEED_PROOF="${request_proof}" \
            SEED_IDP_ALIAS="${request_idp}" SEED_IDP_SUB="${request_idp_sub}" <<'EOS'
# A form value may carry a newline as easily as a space; flatten every run of
# whitespace first, so the words agree with the portal's own split.
name="$(printf '%s' "$SEED_NAME" | tr -s '[:space:]' ' ')"
read -r first rest <<< "$name"
uid="$($K get users -r "${REALM}" -q username="$SEED_USER" --fields id --format csv --noquotes 2>/dev/null)" || exit 1
mode=created
if [ -n "$uid" ]; then
    attrs="$($K get "users/$uid" -r "${REALM}" --fields attributes 2>/dev/null)" || exit 1
    if printf '%s' "$attrs" | grep -qF "${SEED_PROOF}:ready"; then
        # Provisioned on an earlier pass: leave the account's own later changes
        # alone; the caller enables it once acceptance is durable.
        echo resumed
        exit 0
    fi
    if ! printf '%s' "$attrs" | grep -qF "${SEED_PROOF}"; then
        # An account made before the proof attribute existed is ours only when
        # the request's external identity is already linked to it.
        if [ -n "${SEED_IDP_ALIAS:-}" ]; then
            links="$($K get "users/$uid/federated-identity" -r "${REALM}" \
                --fields identityProvider,userId --format csv --noquotes 2>/dev/null | tr -d '\r')"
            printf '%s\n' "$links" | grep -Fxq -- "${SEED_IDP_ALIAS},${SEED_IDP_SUB}" || {
                echo taken
                exit 0
            }
        else
            echo taken
            exit 0
        fi
        $K update "users/$uid" -r "${REALM}" -s "attributes.talosCloudSignup=[\"${SEED_PROOF}\"]" >/dev/null || exit 1
    fi
    mode=resumed
    # Stay disabled while this retry may still set the password, so nobody can
    # sign in and change it between passes.
    $K update "users/$uid" -r "${REALM}" -s enabled=false >/dev/null || exit 1
fi
profile=(-s firstName="$first")
if [ -n "$rest" ]; then
    profile+=(-s lastName="$rest")
fi
if [ "$mode" = created ]; then
    # The realm refuses a second user with one recovery address; catching it
    # here marks the request a failure instead of retrying it forever.
    if [ -n "$($K get users -r "${REALM}" -q email="$SEED_EMAIL" -q exact=true --fields id --format csv --noquotes 2>/dev/null | tr -d '\r' | tail -n1)" ]; then
        echo taken
        exit 0
    fi
    $K create users -r "${REALM}" -s username="$SEED_USER" -s email="$SEED_EMAIL" \
        -s enabled=false -s emailVerified=true \
        -s "attributes.talosCloudSignup=[\"${SEED_PROOF}\"]" "${profile[@]}" >/dev/null || exit 1
    uid="$($K get users -r "${REALM}" -q username="$SEED_USER" --fields id --format csv --noquotes)" || exit 1
    if ! $K get "users/$uid" -r "${REALM}" --fields attributes 2>/dev/null | grep -qF "${SEED_PROOF}"; then
        $K update "users/$uid" -r "${REALM}" -s "attributes.talosCloudSignup=[\"${SEED_PROOF}\"]" >/dev/null || exit 1
    fi
fi
$K set-password -r "${REALM}" --username "$SEED_USER" --new-password "$SEED_PASS" >/dev/null || exit 1
for g in $SEED_GROUPS; do
    gid=""
    while IFS=, read -r cand cname; do
        [ "$cname" = "$g" ] && { gid="$cand"; break; }
    done < <($K get groups -r "${REALM}" -q search="$g" --fields id,name --format csv --noquotes 2>/dev/null)
    [ -n "$gid" ] || exit 1
    $K update "users/$uid/groups/$gid" -r "${REALM}" -n >/dev/null 2>&1 || true
done
# Verify every required group is actually present: a swallowed update failure
# must not let the ready marker hide a missing membership on retry.
current_groups="$($K get "users/$uid/groups" -r "${REALM}" --fields name --format csv --noquotes 2>/dev/null)" || exit 1
for g in $SEED_GROUPS; do
    printf '%s\n' "$current_groups" | grep -qx "$g" || exit 1
done
if [ -n "${SEED_IDP_ALIAS:-}" ]; then
    links="$($K get "users/$uid/federated-identity" -r "${REALM}" \
        --fields identityProvider,userId --format csv --noquotes 2>/dev/null | tr -d '\r')"
    if ! printf '%s\n' "$links" | grep -Fxq -- "${SEED_IDP_ALIAS},${SEED_IDP_SUB}"; then
        if ! $K create "users/$uid/federated-identity/$SEED_IDP_ALIAS" -r "${REALM}" \
            -s identityProvider="$SEED_IDP_ALIAS" -s userId="$SEED_IDP_SUB" \
            -s userName="$SEED_EMAIL" >/dev/null; then
            if [ "$mode" = created ]; then
                # No half-made account: the next pass starts from a free username.
                $K delete "users/$uid" -r "${REALM}" >/dev/null 2>&1 || true
            fi
            exit 1
        fi
    fi
fi
# The ready marker makes a later retry skip provisioning instead of resetting
# credentials or details the member has changed since.
$K update "users/$uid" -r "${REALM}" -s "attributes.talosCloudSignup=[\"${SEED_PROOF}:ready\"]" >/dev/null || exit 1
echo "$mode"
EOS
        )" || result=""
        result="$(printf '%s\n' "${result}" | grep -E '^(created|resumed|taken)$' | tail -n1)"

        case "${result}" in
            created|resumed)
                # The request stays `creating` until the proof is written, so a
                # later pass resumes the provisioning and finishes the request.
                if ! persist_acceptance "${request_file}" "${request_email}"; then
                    echo "    retry   ${request_email}: the acceptance record could not be written" >&2
                    continue
                fi
                # Sign-in becomes possible only after the acceptance proof is
                # durable on the volume.
                if ! keycloak_enable_user "${request_email}"; then
                    echo "    retry   ${request_email}: the account could not be enabled" >&2
                    continue
                fi
                if [ "${result}" = created ]; then
                    echo "    created ${request_email}"
                else
                    echo "    resumed ${request_email}"
                fi
                mark_request "${request_file}" created
                ;;
            taken)
                # Never touch the acceptance record here: it may belong to the
                # existing account through /account/terms, not to this request.
                echo "    failed  ${request_email}: already registered"
                mark_request "${request_file}" failed taken
                ;;
            *) echo "    retry   ${request_email}: the realm did not answer" >&2 ;;
        esac
    done
fi

# --- retention sweeps --------------------------------------------------------
# Stale sign-up requests (24 h), expired deletion tombstones (30 days) and
# tester sign-ups past 12 months are removed on every seeder pass.
if [ -n "${signup_dir}" ] && [ -d "${signup_dir}/requests" ]; then
    # Expire request records and the namespace reservation matching each one,
    # so an abandoned sign-up cannot hold its slug forever. A reservation that
    # belongs to another address is left alone.
    for stale_request in "${signup_dir}/requests"/*.json; do
        [ -e "${stale_request}" ] || continue
        [ -n "$(find "${stale_request}" -maxdepth 1 -mmin +$((24 * 60)) 2>/dev/null)" ] || continue
        # A minimized failed/created record no longer carries .email; its file
        # name is the address the request was queued for.
        stale_email="$(jq -r '.email // empty' "${stale_request}" 2>/dev/null || true)"
        stale_email="${stale_email:-$(basename "${stale_request}" .json)}"
        stale_token="$(jq -r '.namespaceToken // empty' "${stale_request}" 2>/dev/null || true)"
        stale_ns="$(printf '%s' "${stale_email%%@*}" | tr '[:upper:]' '[:lower:]' |
            sed -E 's/[^a-z0-9]+/-/g; s/^-|-$//g')"
        reservation="${signup_dir}/requests/.slug-${stale_ns}"
        reservation_ok=yes
        reservation_list=()
        for candidate_reservation in "${reservation}" "${reservation}".*; do
            [ -e "${candidate_reservation}" ] || continue
            if ! IFS= read -r reservation_holder < "${candidate_reservation}" ||
                [ -z "${reservation_holder}" ]; then
                reservation_ok=no
                echo "WARN: could not read stale namespace reservation ${candidate_reservation}" >&2
                break
            fi
            reservation_list+=("${candidate_reservation}")
        done
        # Remove the request first so reservations keep blocking a racer
        # until both files have been retired.
        if [ "${reservation_ok}" = yes ]; then
            if ! rm -f -- "${stale_request}"; then
                reservation_ok=no
                echo "WARN: could not remove expired sign-up request ${stale_request}" >&2
            fi
        fi
        if [ "${reservation_ok}" = yes ] && [ ! -e "${stale_request}" ]; then
            for candidate_reservation in "${reservation_list[@]}"; do
                reservation_holder=""
                reservation_token=""
                {
                    IFS= read -r reservation_holder || true
                    IFS= read -r reservation_token || true
                } < "${candidate_reservation}"
                if [ -z "${reservation_holder}" ]; then
                    echo "WARN: could not read stale namespace reservation ${candidate_reservation}" >&2
                    continue
                fi
                if [ -z "${stale_token}" ] ||
                    [ "${reservation_token}" != "${stale_token}" ] ||
                    [ "${reservation_holder}" != "${stale_email}" ]; then
                    continue
                fi
                rm -f -- "${candidate_reservation}" ||
                    echo "WARN: could not remove stale namespace reservation ${candidate_reservation}" >&2
            done
        fi
    done
    for stale_reservation in "${signup_dir}/requests"/.slug-*; do
        [ -e "${stale_reservation}" ] || continue
        [ -n "$(find "${stale_reservation}" -maxdepth 1 -mmin +$((24 * 60)) 2>/dev/null)" ] || continue
        abandoned_reservation="${stale_reservation}.abandoned.$$"
        if ! mv -- "${stale_reservation}" "${abandoned_reservation}" 2>/dev/null; then
            continue
        fi
        stale_holder=""
        if ! IFS= read -r stale_holder < "${abandoned_reservation}"; then
            if [ ! -e "${stale_reservation}" ]; then
                if ln -- "${abandoned_reservation}" "${stale_reservation}" 2>/dev/null; then
                    rm -f -- "${abandoned_reservation}" 2>/dev/null || true
                else
                    rm -f -- "${abandoned_reservation}" 2>/dev/null || true
                fi
            else
                rm -f -- "${abandoned_reservation}" 2>/dev/null || true
            fi
            echo "WARN: could not read abandoned namespace reservation ${stale_reservation}" >&2
            continue
        fi
        if [ -n "${stale_holder}" ] && [ -e "${signup_dir}/requests/${stale_holder}.json" ]; then
            if [ ! -e "${stale_reservation}" ]; then
                ln -- "${abandoned_reservation}" "${stale_reservation}" 2>/dev/null || true
            fi
            rm -f -- "${abandoned_reservation}" 2>/dev/null || true
            continue
        fi
        rm -f -- "${abandoned_reservation}" ||
            echo "WARN: could not remove abandoned namespace reservation ${stale_reservation}" >&2
    done
    for cleanup_marker in "${signup_dir}/requests"/.cleanup-*; do
        [ -e "${cleanup_marker}" ] || continue
        cleanup_name="${cleanup_marker##*/}"
        cleanup_slug="${cleanup_name#.cleanup-}"
        cleanup_token=""
        if ! IFS= read -r cleanup_token < "${cleanup_marker}" || [ -z "${cleanup_token}" ]; then
            echo "WARN: could not read sign-up cleanup marker ${cleanup_marker}" >&2
            continue
        fi
        cleanup_pending=no
        if [ -n "${deletion_dir:-}" ] && [ -d "${deletion_dir}" ]; then
            for pending_file in "${deletion_dir}"/*.json; do
                [ -e "${pending_file}" ] || continue
                if [ "$(jq -r '.status // ""' "${pending_file}" 2>/dev/null)" = "pending" ] &&
                    [ "$(jq -r '.slug // ""' "${pending_file}" 2>/dev/null)" = "${cleanup_slug}" ]; then
                    cleanup_pending=yes
                    break
                fi
            done
        fi
        if [ "${cleanup_pending}" = yes ]; then
            continue
        fi
        cleanup_ok=yes
        cleanup_request_file="${signup_dir}/requests/${cleanup_slug}.json"
        for reservation in "${signup_dir}/requests/.slug-${cleanup_slug}" \
            "${signup_dir}/requests/.slug-${cleanup_slug}".*; do
            [ -e "${reservation}" ] || continue
            cleanup_holder=""
            cleanup_res_token=""
            {
                IFS= read -r cleanup_holder || true
                IFS= read -r cleanup_res_token || true
            } < "${reservation}"
            if [ -z "${cleanup_holder}" ]; then
                echo "WARN: could not read sign-up reservation ${reservation}" >&2
                cleanup_ok=no
                continue
            fi
            [ "${cleanup_res_token}" = "${cleanup_token}" ] || continue
            cleanup_request_file="${signup_dir}/requests/${cleanup_holder}.json"
            if [ -e "${cleanup_request_file}" ]; then
                if [ "$(jq -r '.namespaceToken // empty' "${cleanup_request_file}" 2>/dev/null || true)" != "${cleanup_token}" ] ||
                    ! rm -f -- "${cleanup_request_file}"; then
                    echo "WARN: could not clean up sign-up request ${cleanup_request_file}" >&2
                    cleanup_ok=no
                    continue
                fi
            fi
            rm -f -- "${reservation}" || {
                echo "WARN: could not remove stale namespace reservation ${reservation}" >&2
                cleanup_ok=no
            }
        done
        if [ "${cleanup_ok}" = yes ] && [ ! -e "${cleanup_request_file}" ]; then
            rm -f -- "${cleanup_marker}" ||
                echo "WARN: could not remove sign-up cleanup marker ${cleanup_marker}" >&2
        elif [ -e "${cleanup_request_file}" ] &&
            [ "$(jq -r '.namespaceToken // empty' "${cleanup_request_file}" 2>/dev/null || true)" = "${cleanup_token}" ]; then
            rm -f -- "${cleanup_request_file}" || true
            [ ! -e "${cleanup_request_file}" ] &&
                rm -f -- "${cleanup_marker}" 2>/dev/null || true
        fi
    done
fi
core_db="${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}"
if ! tester_table="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
    psql -U postgres -d "${core_db}" -tAc \
    "SELECT to_regclass('public.tester_signups') IS NOT NULL" 2>/dev/null)"; then
    echo "WARN: could not inspect tester_signups for the retention sweep" >&2
elif [ "${tester_table}" = "t" ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${core_db}" -v ON_ERROR_STOP=1 \
        -c "DELETE FROM tester_signups WHERE created_at < now() - interval '12 months'" \
        >/dev/null 2>&1 || echo "WARN: the tester_signups retention sweep failed" >&2
fi

# --- 2c. account removal requests -------------------------------------------
#
# A member confirming removal on the portal leaves a request on the volume both
# pods mount, due 24 hours later. This is where an account is actually removed:
# the portal administers nothing, and the CronJob runs this script every minute.
# Every step tolerates an earlier partial pass, so a failure is retried on the
# next run; the realm user is deleted last, once every other piece is gone.
deletion_dir="${DELETION_DIR:-}"
deletion_dir="${deletion_dir%/}"
# The host's make seed points only at the deletion directory, so the signup
# reservation is next to it; never use that path to process signup requests.
signup_cleanup_dir="${signup_dir:-}"
if [ -z "${signup_cleanup_dir}" ] && [ -n "${deletion_dir}" ]; then
    signup_cleanup_dir="$(dirname "${deletion_dir}")/signup"
fi
# A service account is the client's own identity, not a declared person: creating
# it as a user would leave a user nobody can sign in as.
declared_users="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get configmap keycloak-realm -o json 2>/dev/null |
    jq -c '.data | to_entries[] | select(.key | endswith(".json")) | .value | fromjson
             | .users[] | select(.serviceAccountClientId == null)
             | {username, email, password: .credentials[0].value,
                          groups: [(.groups // [])[] | sub("^/"; "")]}' 2>/dev/null)"
[ -n "${declared_users}" ] || fail "could not read the declared users from the keycloak-realm configmap"
declared_logins="$(printf '%s\n' "${declared_users}" | jq -r '.username // empty' 2>/dev/null | sort -u)"
publish_shared_file() { # <target> <content>
    local target="$1" content="$2" tmp
    tmp="${target}.tmp.$$"
    if printf '%s\n' "${content}" > "${tmp}" 2>/dev/null &&
        mv -f "${tmp}" "${target}" 2>/dev/null; then
        return 0
    fi
    rm -f "${tmp}" 2>/dev/null || true
    return 1
}

# Tell the portal which accounts own the cached seeder tokens or are declared in
# the realm template, so it refuses a removal the seeder would only fail later.
if [ -n "${deletion_dir}" ]; then
    mkdir -p "${deletion_dir}" 2>/dev/null || true
    publish_shared_file "${deletion_dir}/.token-owner" "${cached_token_owners}" ||
        echo "WARN: could not publish the cached token owner list" >&2
    publish_shared_file "${deletion_dir}/.declared" "${declared_logins}" ||
        fail "could not publish the declared account list"
fi

deletion_due() { # <file>
    local due now
    due="$(jq -r '.dueAt // empty' "$1" 2>/dev/null)" || return 1
    [[ "${due}" =~ ^[0-9]+$ ]] || return 1
    now="$(date +%s)"
    [ "${due}" -le "${now}" ]
}

mark_deletion_done() { # <file> <login> <slug>
    local now login_hash slug_hash base target request_id extra
    now="$(date +%s)"
    login_hash="$(printf '%s' "$2" | sha256sum | cut -d' ' -f1)"
    slug_hash="$(printf '%s' "$3" | sha256sum | cut -d' ' -f1)"
    extra="$(address_hashes_json "$2")" || return 1
    target="$1"
    base="$(basename "$1")"
    if ! [[ "${base}" =~ ^[0-9a-f]{64}\.[0-9a-f]{16}\.json$ ]]; then
        request_id="$(openssl rand -hex 8)"
        target="${deletion_dir}/${slug_hash}.${request_id}.json"
    fi
    jq --argjson at "${now}" --arg lh "${login_hash}" --arg sh "${slug_hash}" \
        --argjson extra "${extra}" \
        '(.emailHashes // []) as $h
         | {status: "deleted", deletedAt: $at, slugHash: $sh, loginHash: $lh,
            emailHashes: (($h + $extra) | unique)}' \
        "$1" > "${target}.tmp" &&
        chmod 600 "${target}.tmp" &&
        mv "${target}.tmp" "${target}" || {
        rm -f "${target}.tmp"
        return 1
    }
    if [ "${target}" != "$1" ]; then
        if ! rm -f -- "$1"; then
            rm -f -- "${target}"
            return 1
        fi
    fi
}

mark_deletion_failed() { # <file> <reason> <login> <slug>
    local login_hash slug_hash
    login_hash="$(printf '%s' "$3" | sha256sum | cut -d' ' -f1)"
    slug_hash="$(printf '%s' "$4" | sha256sum | cut -d' ' -f1)"
    jq --arg reason "$2" --arg lh "${login_hash}" --arg sh "${slug_hash}" \
        '{status: "failed", reason: $reason, slugHash: $sh, loginHash: $lh}' "$1" > "${1}.tmp" &&
        mv "${1}.tmp" "$1" && chmod 600 "$1"
}

nextcloud_remove_mounts() { # <uid>
    local uid="$1" mounts rows id point type users groups
    mounts="$(nextcloud_occ files_external:list --output=json --all 2>/dev/null)" || return 1
    if ! jq -e 'type == "array"' <<<"${mounts}" >/dev/null 2>&1; then
        return 1
    fi
    rows="$(jq -r --arg uid "${uid}" '
        .[]
        | select(((.applicable_users // []) | index($uid)) != null)
        | [.mount_id,
           (((.applicable_users // []) | length) | tostring),
           (((.applicable_groups // []) | length) | tostring)] | @tsv
    ' <<<"${mounts}" 2>/dev/null)" || return 1
    while IFS=$'\t' read -r id users groups; do
        [ -n "${id}" ] || continue
        if [ "${users}" = "1" ] && [ "${groups}" = "0" ]; then
            # Deleting the last applicable user would leave the mount global.
            nextcloud_occ files_external:delete "${id}" --yes >/dev/null || return 1
        else
            # A shared or group mount keeps its other members; only this user's
            # applicability goes.
            nextcloud_occ files_external:applicable --remove-user "${uid}" --no-interaction "${id}" >/dev/null || return 1
        fi
    done <<<"${rows}"
}

# Nextcloud's own erasure procedure: user:delete leaves rows attributed to the
# departed account in the comments tables, so they go first (idempotently).
nextcloud_purge_comments() { # <uid>
    local uid="$1"
    printf '%s' "${uid}" | "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php -r '
$uid = trim((string)stream_get_contents(STDIN));
require "/var/www/html/lib/base.php";
$db = \OC::$server->get(\OCP\IDBConnection::class);
$prefix = \OC::$server->get(\OCP\IConfig::class)->getSystemValueString("dbtableprefix", "oc_");
$db->executeStatement("DELETE FROM {$prefix}comments WHERE actor_type = ? AND actor_id = ?", ["users", $uid]);
$db->executeStatement("DELETE FROM {$prefix}comments_read_markers WHERE user_id = ?", [$uid]);'
}

nextcloud_delete_user() { # <uid>
    local uid="$1" deployed users
    if ! deployed="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud -o name 2>&1)"; then
        case "${deployed}" in
            *NotFound*)
                echo "WARN: Nextcloud is not deployed; cannot verify ${uid}'s data is gone" >&2
                return 1
                ;;
            *)
                echo "WARN: could not read the Nextcloud deployment: ${deployed}" >&2
                return 1
                ;;
        esac
    fi
    nextcloud_remove_mounts "${uid}" || {
        echo "WARN: Nextcloud could not remove the drive mount for ${uid}" >&2
        return 1
    }
    users="$(nextcloud_occ user:list --output=json --limit=0 2>/dev/null)" || {
        echo "WARN: Nextcloud could not list users for ${uid}" >&2
        return 1
    }
    if ! jq -e 'type == "object"' <<<"${users}" >/dev/null 2>&1; then
        echo "WARN: Nextcloud returned an unreadable user list" >&2
        return 1
    fi
    nextcloud_purge_comments "${uid}" >/dev/null || {
        echo "WARN: Nextcloud could not remove comments for ${uid}" >&2
        return 1
    }
    if ! jq -e --arg uid "${uid}" 'has($uid)' <<<"${users}" >/dev/null 2>&1; then
        return 0
    fi
    nextcloud_occ user:delete --no-interaction "${uid}" >/dev/null || {
        echo "WARN: Nextcloud could not delete ${uid}" >&2
        return 1
    }
    echo "    nextcloud ${uid}"
}

nextcloud_verify_absent() { # <uid>
    local uid="$1" deployed users
    if ! deployed="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud -o name 2>&1)"; then
        echo "WARN: Nextcloud is not deployed; cannot verify ${uid} is gone" >&2
        return 1
    fi
    users="$(nextcloud_occ user:list --output=json --limit=0 2>/dev/null)" || {
        echo "WARN: Nextcloud could not verify ${uid} is gone" >&2
        return 1
    }
    if ! jq -e 'type == "object"' <<<"${users}" >/dev/null 2>&1; then
        echo "WARN: Nextcloud returned an unreadable user list" >&2
        return 1
    fi
    if jq -e --arg uid "${uid}" 'has($uid)' <<<"${users}" >/dev/null 2>&1; then
        echo "WARN: Nextcloud recreated ${uid} during removal" >&2
        return 1
    fi
}

forgejo_delete_user() { # <username>
    local forge_user="$1" code
    code="$(api -o /dev/null -w '%{http_code}' "${FORGEJO_URL}/api/v1/users/${forge_user}")"
    case "${code}" in
        200) ;;
        404) return 0 ;;
        *)
            echo "WARN: Forgejo answered ${code} reading ${forge_user}" >&2
            return 1
            ;;
    esac
    forgejo admin user delete --username "${forge_user}" --purge >/dev/null 2>&1 || {
        echo "WARN: Forgejo could not purge ${forge_user}" >&2
        return 1
    }
    echo "    forgejo ${forge_user}"
}

storage_release_key() { # <access-key-id>
    [ -n "$1" ] || return 0
    gateway_admin DeleteKey "$(jq -nc --arg id "$1" '{id: $id}')" >/dev/null 2>&1 || true
}

# A key belongs to this account only when it is unique by id and every bucket
# it is granted on is one we proved owned; shared or ambiguous keys stay.
storage_key_owned() { # <keys-json> <owned-bucket-ids> <access-key-id> [require-grant]
    jq -e --arg id "$3" --argjson owned "$2" --arg require "${4:-no}" '
        [.[] | select(.accessKeyId == $id)] as $key
        | ($key | length) == 1
          and (($key[0].buckets // [])
            | if $require == "yes" then length > 0 else true end)
          and (($key[0].buckets // [])
            | all(.id as $bucket | ($owned | index($bucket)) != null))
    ' <<<"$1" >/dev/null 2>&1
}

# Verified key ids for one account, persisted across retries so a credential
# whose bucket is already gone can still be deleted by id, never by name.
storage_state_file() {
    printf '%s/.storage-%s.json' "${deletion_dir}" "$1"
}

storage_state_load() { # <slug>
    local file
    file="$(storage_state_file "$1")"
    [ -f "${file}" ] || return 0
    jq -r 'if type == "array" then .[] else error("bad") end' "${file}" 2>/dev/null || return 1
}

storage_state_save() { # <slug> <newline-ids>
    local file tmp
    file="$(storage_state_file "$1")"
    tmp="${file}.${$}.tmp"
    if ! jq -Rn '[inputs | select(. != "")] | unique' <<<"$2" > "${tmp}"; then
        rm -f "${tmp}"
        return 1
    fi
    mv "${tmp}" "${file}" && chmod 600 "${file}"
}

storage_delete_account() { # <slug> <namespace>
    local slug="$1" namespace="$2" buckets bucket_list="" keys_json
    local id bucket info kid temp_json temp_access temp_secret config
    local owner_id="" marker_id="" owner_from_secret=no owner_candidates marker_candidates
    local owner_count marker_count id_in_state require_grant
    local owned_buckets="" candidate_ids="" owned_bucket_ids key_ids="" state_ids=""
    local credential_ids ambiguous=no
    local after_buckets leftover_buckets
    local default_bucket="${namespace}-default" owner_key="${namespace}-default"
    local marker_name="owner-${namespace}" secret_name="s3-member-${slug}"
    local -a aws_env
    buckets="$(gateway_list_buckets)" || {
        echo "WARN: the storage gateway could not list buckets for ${slug}" >&2
        return 1
    }
    keys_json="$(gateway_list_keys)" || {
        echo "WARN: the storage gateway could not list keys for ${slug}" >&2
        return 1
    }
    state_ids="$(storage_state_load "${slug}")" || {
        echo "WARN: storage key state for ${slug} is unreadable" >&2
        return 1
    }
    owner_id="$(secret_value "${secret_name}" access-key-id)"
    if [ -n "${owner_id}" ]; then
        if jq -e --arg id "${owner_id}" --arg name "${owner_key}" \
            'any(.[]; .accessKeyId == $id and .name == $name)' <<<"${keys_json}" >/dev/null 2>&1; then
            owner_from_secret=yes
        else
            echo "WARN: ${secret_name} names no live key of this account; ignoring it" >&2
            owner_id=""
        fi
    fi
    if [ -z "${owner_id}" ]; then
        owner_candidates="$(jq -r --arg name "${owner_key}" \
            '[.[] | select(.name == $name) | .accessKeyId] | .[]' <<<"${keys_json}")" || return 1
        owner_count="$(printf '%s\n' "${owner_candidates}" | grep -c . || true)"
        if [ "${owner_count}" -eq 1 ]; then owner_id="${owner_candidates}"; fi
    fi
    marker_candidates="$(jq -r --arg name "${marker_name}" \
        '[.[] | select(.name == $name) | .accessKeyId] | .[]' <<<"${keys_json}")" || return 1
    marker_count="$(printf '%s\n' "${marker_candidates}" | grep -c . || true)"
    if [ "${marker_count}" -eq 1 ]; then
        marker_id="${marker_candidates}"
    elif [ "${marker_count}" -gt 1 ]; then
        echo "WARN: multiple ownership markers for ${slug}; refusing to pick one" >&2
    fi

    bucket_list="$(jq -r --arg ns "${namespace}" '
        .[] | . as $b
        | ($b.globalAliases | map(select(startswith($ns + "-"))) | .[0]) as $alias
        | select($alias != null) | [$b.id, $alias] | @tsv
    ' <<<"${buckets}" 2>/dev/null)" || {
        echo "WARN: the storage gateway returned an unreadable bucket list" >&2
        return 1
    }
    while IFS=$'\t' read -r id bucket; do
        [ -n "${id}" ] && [ -n "${bucket}" ] || continue
        info="$(gateway_admin GetBucketInfo "$(jq -nc --arg id "${id}" '{id: $id}')" 2>/dev/null)" || {
            echo "WARN: the storage gateway could not read bucket ${bucket}" >&2
            return 1
        }
        if [ "${bucket}" = "${default_bucket}" ]; then
            if [ -z "${owner_id}" ] || ! jq -e --arg id "${owner_id}" \
                'any(.keys[]?; .accessKeyId == $id)' <<<"${info}" >/dev/null 2>&1; then
                echo "WARN: leaving ${bucket} untouched: no seeded key grant proves ownership" >&2
                ambiguous=yes
                continue
            fi
        elif [ -z "${marker_id}" ] || ! jq -e --arg id "${marker_id}" \
            'any(.keys[]?; .accessKeyId == $id)' <<<"${info}" >/dev/null 2>&1; then
            echo "WARN: leaving ${bucket} untouched: no ownership marker proves it" >&2
            ambiguous=yes
            continue
        fi
        owned_buckets="${owned_buckets}${id}"$'\t'"${bucket}"$'\n'
    done <<<"${bucket_list}"
    if [ "${ambiguous}" = yes ]; then
        echo "WARN: storage removal for ${slug} is incomplete: unproven namespace buckets remain" >&2
        return 1
    fi

    owned_bucket_ids="$(printf '%s\n' "${owned_buckets}" | cut -f1 | grep . | jq -Rnc '[inputs]' || echo '[]')"
    candidate_ids="${state_ids}"$'\n'"${owner_id}"$'\n'"${marker_id}"$'\n'
    while IFS= read -r kid; do
        [ -n "${kid}" ] || continue
        if ! jq -e --arg id "${kid}" 'any(.[]; .accessKeyId == $id)' <<<"${keys_json}" >/dev/null 2>&1; then
            continue
        fi
        id_in_state=no
        case $'\n'"${state_ids}"$'\n' in
            *$'\n'"${kid}"$'\n'*) id_in_state=yes ;;
        esac
        require_grant=yes
        if [ "${id_in_state}" = yes ] ||
            { [ "${kid}" = "${owner_id}" ] && [ "${owner_from_secret}" = yes ]; }; then
            require_grant=no
        fi
        if storage_key_owned "${keys_json}" "${owned_bucket_ids}" "${kid}" "${require_grant}"; then
            key_ids="${key_ids}"$'\n'"${kid}"
        else
            echo "WARN: key ${kid} is unverified, shared or ambiguous for ${slug}; leaving it" >&2
        fi
    done <<<"$(printf '%s\n' "${candidate_ids}" | sort -u)"
    state_ids="${key_ids}"
    storage_state_save "${slug}" "${state_ids}" || {
        echo "WARN: could not record storage key state for ${slug}" >&2
        return 1
    }

    if [ -n "${owned_buckets}" ]; then
        temp_json="$(gateway_admin CreateKey "$(jq -nc --arg n "delete-${slug}-$(date +%s)" \
            '{name: $n, neverExpires: true}')" 2>/dev/null)" || {
            echo "WARN: the storage gateway could not mint a temporary key for ${slug}" >&2
            return 1
        }
        temp_access="$(jq -r '.accessKeyId // empty' <<<"${temp_json}" 2>/dev/null || true)"
        temp_secret="$(jq -r '.secretAccessKey // empty' <<<"${temp_json}" 2>/dev/null || true)"
        if [ -z "${temp_access}" ]; then
            echo "WARN: the storage gateway returned no temporary key for ${slug}" >&2
            return 1
        fi
        if [ -z "${temp_secret}" ]; then
            storage_release_key "${temp_access}"
            echo "WARN: the storage gateway returned no secret for its temporary key" >&2
            return 1
        fi
        key_ids="${key_ids}"$'\n'"${temp_access}"
        state_ids="${state_ids}"$'\n'"${temp_access}"
        if ! storage_state_save "${slug}" "${state_ids}"; then
            storage_release_key "${temp_access}"
            echo "WARN: could not record temporary key state for ${slug}" >&2
            return 1
        fi
        config="$(mktemp)"
        printf '[default]\ns3 =\n    addressing_style = path\n' > "${config}"
        aws_env=(
            "AWS_ACCESS_KEY_ID=${temp_access}"
            "AWS_SECRET_ACCESS_KEY=${temp_secret}"
            "AWS_DEFAULT_REGION=talos-cloud"
            "AWS_CONFIG_FILE=${config}"
        )
        for candidate in /etc/ssl/certs/mkcert-rootCA.pem "${SSL_CERT_FILE:-}" \
            "${HOME:-}/.local/share/mkcert/rootCA.pem"; do
            if [ -n "${candidate}" ] && [ -f "${candidate}" ]; then
                aws_env+=("AWS_CA_BUNDLE=${candidate}")
                break
            fi
        done
        while IFS=$'\t' read -r id bucket; do
            [ -n "${id}" ] && [ -n "${bucket}" ] || continue
            info="$(gateway_admin GetBucketInfo "$(jq -nc --arg id "${id}" '{id: $id}')" 2>/dev/null)" || {
                rm -f "${config}"
                storage_release_key "${temp_access}"
                echo "WARN: the storage gateway could not read bucket ${bucket}" >&2
                return 1
            }
            # Credential keys go before their bucket, so a failed bucket delete
            # cannot leave them undiscoverable on the next pass.
            credential_ids="$(jq -r --arg alias "${bucket}" --arg ns "${namespace}" '
                .keys[]?
                | . as $k
                | ($alias | ltrimstr($ns + "-")) as $label
                | select(($k.name | startswith($alias + "."))
                    and (($k.bucketLocalAliases // $k.localAliases // []) | index($label) != null))
                | $k.accessKeyId
            ' <<<"${info}" 2>/dev/null)" || {
                rm -f "${config}"
                storage_release_key "${temp_access}"
                echo "WARN: the storage gateway returned unreadable grants for ${bucket}" >&2
                return 1
            }
            while IFS= read -r kid; do
                [ -n "${kid}" ] || continue
                if ! storage_key_owned "${keys_json}" "${owned_bucket_ids}" "${kid}" yes; then
                    echo "WARN: credential key ${kid} on ${bucket} is shared; leaving it" >&2
                    continue
                fi
                state_ids="${state_ids}"$'\n'"${kid}"
                if ! storage_state_save "${slug}" "${state_ids}"; then
                    rm -f "${config}"
                    storage_release_key "${temp_access}"
                    echo "WARN: could not record credential key ${kid}" >&2
                    return 1
                fi
                if ! gateway_admin DeleteKey "$(jq -nc --arg id "${kid}" '{id: $id}')" >/dev/null 2>&1; then
                    rm -f "${config}"
                    storage_release_key "${temp_access}"
                    echo "WARN: the storage gateway could not delete credential key ${kid}" >&2
                    return 1
                fi
                state_ids="$(printf '%s\n' "${state_ids}" | grep -Fvx -- "${kid}" || true)"
                if ! storage_state_save "${slug}" "${state_ids}"; then
                    rm -f "${config}"
                    storage_release_key "${temp_access}"
                    echo "WARN: could not update credential key state for ${slug}" >&2
                    return 1
                fi
            done <<<"$(printf '%s\n' "${credential_ids}" | sort -u)"
            if ! gateway_admin AllowBucketKey "$(jq -nc --arg b "${id}" --arg k "${temp_access}" \
                '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: true}}')" >/dev/null 2>&1; then
                rm -f "${config}"
                storage_release_key "${temp_access}"
                echo "WARN: the storage gateway could not grant the temporary key on ${bucket}" >&2
                return 1
            fi
            if ! env "${aws_env[@]}" aws --endpoint-url https://s3.${TALOS_CLOUD_DOMAIN} \
                s3 rm "s3://${bucket}" --recursive --only-show-errors >/dev/null; then
                rm -f "${config}"
                storage_release_key "${temp_access}"
                echo "WARN: could not empty ${bucket} for ${slug}" >&2
                return 1
            fi
            if ! gateway_admin DeleteBucket "$(jq -nc --arg id "${id}" '{id: $id}')" >/dev/null 2>&1; then
                rm -f "${config}"
                storage_release_key "${temp_access}"
                echo "WARN: the storage gateway could not delete ${bucket}" >&2
                return 1
            fi
        done <<<"${owned_buckets}"
        rm -f "${config}"
    fi

    # A storage request in flight can land after the snapshot; revalidate before
    # removing the evidence or secret, so a leftover bucket stays resolvable.
    after_buckets="$(gateway_list_buckets)" || {
        echo "WARN: the storage gateway could not revalidate buckets for ${slug}" >&2
        return 1
    }
    leftover_buckets="$(jq -r --arg ns "${namespace}" '
        .[] | select(.globalAliases | any(startswith($ns + "-")))
        | (.globalAliases[0] // .id)
    ' <<<"${after_buckets}" 2>/dev/null)" || return 1
    if [ -n "${leftover_buckets}" ]; then
        echo "WARN: storage still holds namespace buckets for ${slug}: ${leftover_buckets}" >&2
        storage_release_key "${temp_access:-}"
        return 1
    fi

    while IFS= read -r kid; do
        [ -n "${kid}" ] || continue
        state_ids="${state_ids}"$'\n'"${kid}"
        if ! storage_state_save "${slug}" "${state_ids}"; then
            echo "WARN: could not record key state for ${kid}" >&2
            return 1
        fi
        if ! gateway_admin DeleteKey "$(jq -nc --arg id "${kid}" '{id: $id}')" >/dev/null 2>&1; then
            echo "WARN: the storage gateway could not delete key ${kid}" >&2
            return 1
        fi
        state_ids="$(printf '%s\n' "${state_ids}" | grep -Fvx -- "${kid}" || true)"
        if ! storage_state_save "${slug}" "${state_ids}"; then
            echo "WARN: could not update key state for ${kid}" >&2
            return 1
        fi
    done <<<"$(printf '%s\n' "${key_ids}" | sort -u)"
    if ! "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete secret "${secret_name}" --ignore-not-found >/dev/null 2>&1; then
        echo "WARN: could not delete secret ${secret_name}" >&2
        return 1
    fi
    # Revalidate buckets after the secret is gone; a leftover bucket must never
    # be reported gone, even if a concurrent request landed after the first scan.
    after_buckets="$(gateway_list_buckets)" || {
        echo "WARN: the storage gateway could not revalidate buckets for ${slug}" >&2
        return 1
    }
    leftover_buckets="$(jq -r --arg ns "${namespace}" '
        .[] | select(.globalAliases | any(startswith($ns + "-")))
        | (.globalAliases[0] // .id)
    ' <<<"${after_buckets}" 2>/dev/null)" || return 1
    if [ -n "${leftover_buckets}" ]; then
        echo "WARN: storage still holds namespace buckets for ${slug}: ${leftover_buckets}" >&2
        return 1
    fi
    if [ -n "$(printf '%s\n' "${state_ids}" | grep . || true)" ]; then
        echo "WARN: storage still holds tracked keys for ${slug}" >&2
        return 1
    fi
    rm -f "$(storage_state_file "${slug}")" || return 1
    echo "    storage ${default_bucket}"
}

sites_sync_paused=no
sites_pause_sync() {
    local probe pods
    if ! probe="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites-sync -o name 2>&1)"; then
        case "${probe}" in
            *NotFound*) return 0 ;;
            *)
                echo "WARN: could not read the sites-sync deployment: ${probe}" >&2
                return 1
                ;;
        esac
    fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment sites-sync --type merge \
        -p '{"spec":{"replicas":0}}' >/dev/null || return 1
    sites_sync_paused=yes
    pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pods -l app.kubernetes.io/name=sites-sync -o name)" || {
        echo "WARN: could not list sites-sync pods" >&2
        return 1
    }
    if [ -n "${pods}" ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
            -l app.kubernetes.io/name=sites-sync \
            --field-selector=status.phase!=Succeeded,status.phase!=Failed \
            --timeout=60s >/dev/null || return 1
    fi
}

sites_resume_sync() {
    [ "${sites_sync_paused}" = yes ] || return 0
    local probe
    if ! probe="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites-sync -o name 2>&1)"; then
        case "${probe}" in
            *NotFound*)
                sites_sync_paused=no
                return 0
                ;;
            *)
                echo "WARN: could not read the sites-sync deployment to resume: ${probe}" >&2
                return 1
                ;;
        esac
    fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment sites-sync --type merge \
        -p '{"spec":{"replicas":1}}' >/dev/null || return 1
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/sites-sync --timeout=180s >/dev/null || return 1
    sites_sync_paused=no
}

sites_drain_owner() { # <owner>
    local owner="$1" selector jobs pods
    selector="${TALOS_CLOUD_DOMAIN}/owner=${owner}"
    jobs="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get jobs -l "${selector}" -o name)" || {
        echo "WARN: could not list site build jobs for ${owner}" >&2
        return 1
    }
    if [ -n "${jobs}" ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete jobs -l "${selector}" \
            --wait=false --ignore-not-found >/dev/null || return 1
    fi
    pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pods -l "${selector}" -o name)" || {
        echo "WARN: could not list site build pods for ${owner}" >&2
        return 1
    }
    if [ -n "${pods}" ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pods -l "${selector}" \
            --wait=true --timeout=60s >/dev/null || return 1
    fi
    pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pods -l "${selector}" -o name)" || {
        echo "WARN: could not verify site build pods for ${owner} drained" >&2
        return 1
    }
    if [ -n "${pods}" ]; then
        echo "WARN: site build pods for ${owner} did not drain" >&2
        return 1
    fi
}

sites_delete_data() { # <owner>
    local owner="$1" data_root target
    [[ "${owner}" =~ ^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$ ]] || return 1
    case "${owner}" in
        deletions|signup)
            echo "WARN: refusing to delete control directory ${owner}" >&2
            return 1
            ;;
    esac
    data_root="$(dirname "${deletion_dir}")"
    case "${data_root}" in
        /*) ;;
        *) return 1 ;;
    esac
    [ "${data_root}" != "/" ] || return 1
    rm -rf -- "${data_root:?}/${owner}" "${data_root:?}/.scm/${owner}" "${data_root:?}/.scm/${owner}.tar"
    for target in "${data_root:?}/${owner}" "${data_root:?}/.scm/${owner}" "${data_root:?}/.scm/${owner}.tar"; do
        if [ -e "${target}" ]; then
            echo "WARN: ${target} still exists after removal" >&2
            return 1
        fi
    done
}

# True when any of the given request ids still has a worker marking it running.
# True when any of the given request ids still has a worker holding it: a
# running status, or a claim lock younger than the worker's stall window (a
# claimant holds the lock across its cancellation check and whole job).
import_status_active() { # <import_dir> <requestId>...
    local import_dir="$1"
    shift
    local request_id lock
    for request_id in "$@"; do
        # The worker heartbeats its claim lock for the whole job, so a fresh
        # lock is the proof a worker is alive; a running status whose lock is
        # gone or stale is an abandoned claim (the worker crashed) and must not
        # block removal for ever.
        lock="${import_dir}/status/${request_id}.lock"
        if [ -f "${lock}" ] && [ -n "$(find "${lock}" -mmin -30 2>/dev/null)" ]; then
            return 0
        fi
    done
    return 1
}

# The member's import requests live under /data/import/requests/<slug>.<id>.json.
import_request_ids() { # <import_dir> <slug>
    local import_dir="$1" slug="$2" request_file name
    for request_file in "${import_dir}"/requests/"${slug}".*.json; do
        [ -e "${request_file}" ] || continue
        name="${request_file##*/}"
        name="${name#"${slug}".}"
        printf '%s\n' "${name%.json}"
    done
}

# Cancels and drains a member's import before any data is erased: the marker
# stops a queued request from ever being claimed and a running worker from
# writing further; the wait keeps the status and marker (and fails the pass) if
# the worker has not stopped, so the next pass retries.
import_cancel_drain() { # <slug>
    local slug="$1" data_root import_dir request_id attempt
    local -a request_ids=()
    [[ "${slug}" =~ ^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$ ]] || return 1
    data_root="$(dirname "${deletion_dir}")"
    case "${data_root}" in
        /*) ;;
        *) return 1 ;;
    esac
    import_dir="${data_root}/import"
    mkdir -p "${import_dir}/cancelled"
    printf '{"slug":"%s"}' "${slug}" > "${import_dir}/cancelled/${slug}.json"
    [ -d "${import_dir}/requests" ] || return 0
    while IFS= read -r request_id; do
        [ -n "${request_id}" ] && request_ids+=("${request_id}")
    done < <(import_request_ids "${import_dir}" "${slug}")
    if [ "${#request_ids[@]}" -gt 0 ]; then
        for attempt in $(seq 1 60); do
            import_status_active "${import_dir}" "${request_ids[@]}" || break
            sleep 2
        done
        if import_status_active "${import_dir}" "${request_ids[@]}"; then
            echo "WARN: an import worker is still running for ${slug}; will retry" >&2
            return 1
        fi
    fi
}

# Removes the member's import artifacts once the drain confirmed the worker
# stopped: request (which carries the sealed token), status, lock, report, map.
import_delete_data() { # <slug>
    local slug="$1" data_root import_dir request_id
    local -a request_ids=()
    [[ "${slug}" =~ ^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$ ]] || return 1
    data_root="$(dirname "${deletion_dir}")"
    case "${data_root}" in
        /*) ;;
        *) return 1 ;;
    esac
    import_dir="${data_root}/import"
    [ -d "${import_dir}" ] || return 0
    if [ -d "${import_dir}/requests" ]; then
        while IFS= read -r request_id; do
            [ -n "${request_id}" ] && request_ids+=("${request_id}")
        done < <(import_request_ids "${import_dir}" "${slug}")
    fi
    if [ "${#request_ids[@]}" -gt 0 ] && import_status_active "${import_dir}" "${request_ids[@]}"; then
        echo "WARN: an import worker is still running for ${slug}; will retry" >&2
        return 1
    fi
    rm -f -- "${import_dir}"/requests/"${slug}".*.json "${import_dir}/maps/${slug}.json"
    for request_id in "${request_ids[@]}"; do
        rm -f -- "${import_dir}/status/${request_id}.json" \
            "${import_dir}/status/${request_id}.lock" \
            "${import_dir}/reports/${request_id}.json"
    done
    rm -f -- "${import_dir}/cancelled/${slug}.json"
    if compgen -G "${import_dir}/requests/${slug}.*.json" >/dev/null ||
        [ -e "${import_dir}/maps/${slug}.json" ]; then
        echo "WARN: import artifacts for ${slug} still exist after removal" >&2
        return 1
    fi
}

# The member's own feedback disappears with the account: the screenshots first
# (a retry can still find their keys while the rows stand), then the reports
# and the comments they wrote on anyone else's. Only the Keycloak subject (the
# id, never reused) matches — never the login, which a later account may hold.
feedback_delete_account() { # <login> <sub>
    local login="$1" sub="$2"
    local present keys key_id="" secret="" config="" key remaining pass candidate
    if ! [[ "${sub}" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        echo "WARN: no Keycloak subject for ${login}; refusing to guess at feedback rows" >&2
        return 1
    fi
    local -a psql_cmd=(
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql --
        psql -U postgres -d "${core_db}" -X -q -v ON_ERROR_STOP=1
    )
    # The marker row is the shared point with the portal: report and comment
    # inserts carry a WHERE NOT EXISTS on it, so a write that starts after this
    # commits is refused, and whatever committed before is deleted below. It is
    # written even when no feedback table exists yet, so the subject stays erased.
    if ! "${psql_cmd[@]}" -v sub="${sub}" >/dev/null <<'SQL'
CREATE TABLE IF NOT EXISTS feedback_erasures (
  subject uuid PRIMARY KEY,
  erased_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO feedback_erasures (subject) VALUES (:'sub'::uuid) ON CONFLICT (subject) DO NOTHING;
SQL
    then
        echo "WARN: could not mark the feedback erasure for ${login}" >&2
        return 1
    fi
    present="$("${psql_cmd[@]}" -At -c "SELECT to_regclass('public.feedback') IS NOT NULL" 2>/dev/null)" || {
        echo "WARN: could not check the feedback schema for ${login}" >&2
        return 1
    }
    [ "${present}" = "t" ] || return 0
    local -a fb_s3_env=()
    # A report that started before the marker can still commit; the passes
    # delete what landed and confirm nothing is left before the removal is done.
    for pass in 1 2 3; do
        keys="$("${psql_cmd[@]}" -At -v sub="${sub}" -f - 2>/dev/null <<'SQL'
SELECT a.object_key FROM feedback_attachments a JOIN feedback f ON f.id = a.feedback_id WHERE f.author_sub = :'sub'::uuid;
SQL
        )" || {
            echo "WARN: could not list feedback screenshots for ${login}" >&2
            rm -f "${config}"
            return 1
        }
        if [ -n "${keys}" ] && [ -z "${key_id}" ]; then
            key_id="$(gateway_list_keys 2>/dev/null | jq -r \
                '[.[] | select(.name == "sites-feedback")] | if length == 1 then .[0].accessKeyId else empty end' 2>/dev/null)" || {
                echo "WARN: the storage gateway could not list keys for the feedback bucket" >&2
                return 1
            }
            if [ -z "${key_id}" ]; then
                echo "WARN: the feedback attachment key is missing or ambiguous" >&2
                return 1
            fi
            secret="$(gateway_admin GetKeyInfo "$(jq -nc --arg id "${key_id}" '{id: $id, showSecretKey: true}')" 2>/dev/null | jq -r '.secretAccessKey // empty')" || secret=""
            if [ -z "${secret}" ]; then
                echo "WARN: the feedback attachment key secret is unreadable" >&2
                return 1
            fi
            config="$(mktemp)"
            printf '[default]\ns3 =\n    addressing_style = path\n' > "${config}"
            fb_s3_env=(
                "AWS_ACCESS_KEY_ID=${key_id}"
                "AWS_SECRET_ACCESS_KEY=${secret}"
                "AWS_DEFAULT_REGION=talos-cloud"
                "AWS_CONFIG_FILE=${config}"
            )
            for candidate in /etc/ssl/certs/mkcert-rootCA.pem "${SSL_CERT_FILE:-}" "${HOME:-}/.local/share/mkcert/rootCA.pem"; do
                if [ -n "${candidate}" ] && [ -f "${candidate}" ]; then
                    fb_s3_env+=("AWS_CA_BUNDLE=${candidate}")
                    break
                fi
            done
        fi
        if [ -n "${keys}" ]; then
            while IFS= read -r key; do
                [ -n "${key}" ] || continue
                if ! env "${fb_s3_env[@]}" aws --endpoint-url https://s3.${TALOS_CLOUD_DOMAIN} \
                    s3 rm "s3://feedback-attachments/${key}" --only-show-errors >/dev/null; then
                    echo "WARN: could not remove feedback screenshot ${key} for ${login}" >&2
                    rm -f "${config}"
                    return 1
                fi
            done <<<"${keys}"
        fi
        if ! "${psql_cmd[@]}" -v sub="${sub}" >/dev/null <<'SQL'
DELETE FROM feedback WHERE author_sub = :'sub'::uuid;
DELETE FROM feedback_comments WHERE author_sub = :'sub'::uuid;
SQL
        then
            echo "WARN: could not remove feedback rows for ${login}" >&2
            rm -f "${config}"
            return 1
        fi
        remaining="$("${psql_cmd[@]}" -At -v sub="${sub}" -f - 2>/dev/null <<'SQL'
SELECT (SELECT count(*) FROM feedback WHERE author_sub = :'sub'::uuid) + (SELECT count(*) FROM feedback_comments WHERE author_sub = :'sub'::uuid);
SQL
        )" || {
            echo "WARN: could not verify the feedback removal for ${login}" >&2
            rm -f "${config}"
            return 1
        }
        if [ "${remaining}" = "0" ]; then
            rm -f "${config}"
            return 0
        fi
    done
    rm -f "${config}"
    echo "WARN: feedback rows for ${login} remain after removal" >&2
    return 1
}

prepare_signup_cleanup() { # <login> <slug>
    local login="$1" slug="$2" requests marker token=""
    [ -n "${signup_cleanup_dir}" ] || return 0
    requests="${signup_cleanup_dir}/requests"
    [ -d "${requests}" ] || return 0
    marker="${requests}/.cleanup-${slug}"
    [ -f "${requests}/${login}.json" ] || return 0
    if ! token="$(jq -r '.namespaceToken // empty' "${requests}/${login}.json" 2>/dev/null)"; then
        echo "WARN: could not read sign-up request ${requests}/${login}.json" >&2
        return 1
    fi
    [ -n "${token}" ] || return 0
    if printf '%s\n' "${token}" > "${marker}.tmp" &&
        chmod 600 "${marker}.tmp" &&
        mv -f "${marker}.tmp" "${marker}"; then
        return 0
    fi
    rm -f "${marker}.tmp"
    echo "WARN: could not record sign-up cleanup marker ${marker}" >&2
    return 1
}

cleanup_signup_request() { # <login> <slug>
    local login="$1" slug="$2" requests holder reservation token="" reservation_token="" marker
    [ -n "${signup_cleanup_dir}" ] || return 0
    requests="${signup_cleanup_dir}/requests"
    [ -d "${requests}" ] || return 0
    marker="${requests}/.cleanup-${slug}"
    if [ -f "${marker}" ]; then
        if ! IFS= read -r token < "${marker}" || [ -z "${token}" ]; then
            echo "WARN: could not read sign-up cleanup marker ${marker}" >&2
            return 1
        fi
    fi
    if [ -f "${requests}/${login}.json" ]; then
        if [ -z "${token}" ]; then
            if ! token="$(jq -r '.namespaceToken // empty' "${requests}/${login}.json" 2>/dev/null)"; then
                echo "WARN: could not read sign-up request ${requests}/${login}.json" >&2
                return 1
            fi
        fi
        if [ -n "${token}" ] && [ ! -f "${marker}" ]; then
            if ! printf '%s\n' "${token}" > "${marker}.tmp" ||
                ! chmod 600 "${marker}.tmp" ||
                ! mv -f "${marker}.tmp" "${marker}"; then
                rm -f "${marker}.tmp"
                echo "WARN: could not record sign-up cleanup marker ${marker}" >&2
                return 1
            fi
        fi
        rm -f -- "${requests}/${login}.json" || return 1
    fi
    for reservation in "${requests}/.slug-${slug}" "${requests}/.slug-${slug}".*; do
        [ -e "${reservation}" ] || continue
        holder=""
        reservation_token=""
        {
            IFS= read -r holder || true
            IFS= read -r reservation_token || true
        } < "${reservation}"
        if [ -z "${holder}" ]; then
            echo "WARN: could not read sign-up reservation ${reservation}" >&2
            return 1
        fi
        if [ -n "${token}" ] &&
            [ "${reservation_token}" = "${token}" ] &&
            [ "${holder}" = "${login}" ]; then
            rm -f -- "${reservation}" || return 1
        fi
    done
    rm -f -- "${marker}" || return 1
}

tester_delete_signups() { # <login>
    local login="$1" user_row count email esc_login table emails_sql history_file history item esc_item
    esc_login="$(printf '%s' "${login}" | sed "s/'/''/g")"
    if ! user_row="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${KEYCLOAK_POSTGRESQL_DATABASE:-keycloak}" -v ON_ERROR_STOP=1 -tAc \
        "SELECT count(*)::text || '|' || coalesce(max(u.email), '') FROM user_entity u JOIN realm r ON r.id = u.realm_id WHERE r.name = '${REALM}' AND lower(u.username) = lower('${esc_login}')" 2>/dev/null)"; then
        echo "WARN: could not read the recovery email for ${login}" >&2
        return 1
    fi
    count="${user_row%%|*}"
    email="${user_row#*|}"
    if [ -z "${count}" ]; then
        echo "WARN: the recovery-email lookup returned nothing for ${login}" >&2
        return 1
    fi
    # Retain the provider's current address in the history so a later retry can
    # still purge by that address after the realm user is gone.
    if [ "${count}" = "1" ]; then
        if [ -z "${email}" ]; then
            echo "WARN: the realm user ${login} has no recovery email; refusing to mark erasure complete" >&2
            return 1
        fi
        if ! record_history_email "${login}" "${email}"; then
            echo "WARN: could not retain the recovery email for ${login}" >&2
            return 1
        fi
    fi
    history_file="$(emails_file_path "${login}")"
    emails_sql="lower('${esc_login}')"
    history_addresses=0
    if [ -f "${history_file}" ]; then
        if ! history="$(cat "${history_file}" 2>/dev/null)"; then
            echo "WARN: the address history for ${login} could not be read" >&2
            return 1
        fi
        while IFS= read -r item; do
            [ -n "${item}" ] || continue
            if ! [[ "${item}" =~ ^[^[:space:]]+@[^[:space:]]+$ ]]; then
                echo "WARN: the address history for ${login} is malformed or unreadable" >&2
                return 1
            fi
            esc_item="$(printf '%s' "${item}" | sed "s/'/''/g")"
            emails_sql="${emails_sql}, lower('${esc_item}')"
            history_addresses=$((history_addresses + 1))
        done <<<"${history}"
    fi
    if [ "${history_addresses}" -eq 0 ] && [ "${count}" != "1" ]; then
        echo "WARN: cannot locate the recovery email for ${login}; refusing to mark erasure complete" >&2
        return 1
    fi
    if ! table="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}" -tAc \
        "SELECT to_regclass('public.tester_signups') IS NOT NULL" 2>/dev/null)"; then
        echo "WARN: could not inspect the tester sign-up table for ${login}" >&2
        return 1
    fi
    case "${table}" in
        f) return 0 ;;
        t) ;;
        *) echo "WARN: unexpected tester sign-up table state for ${login}" >&2; return 1 ;;
    esac
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}" -v ON_ERROR_STOP=1 -c \
        "BEGIN; LOCK TABLE tester_signups IN EXCLUSIVE MODE; DELETE FROM tester_signups WHERE lower(email) IN (${emails_sql}); COMMIT;" >/dev/null 2>&1 || {
        echo "WARN: could not delete tester sign-up rows for ${login}" >&2
        return 1
    }
}

keycloak_disable_user() { # <login>
    local result
    result="$(keycloak_script SEED_USER="$1" <<'EOS'
if ! uid="$($K get users -r "${REALM}" -q username="$SEED_USER" --fields id --format csv --noquotes 2>/dev/null)"; then
    exit 1
fi
if [ -z "$uid" ]; then
    echo absent
    exit 0
fi
$K update "users/$uid" -r "${REALM}" -s enabled=false >/dev/null || exit 1
echo disabled
EOS
)" || return 1
    case "$(printf '%s\n' "${result}" | grep -E '^(disabled|absent)$' | tail -n1)" in
        disabled) echo "    keycloak disabled $1" ;;
        absent) ;;
        *) return 1 ;;
    esac
}

keycloak_delete_user() { # <login>
    local result
    result="$(keycloak_script SEED_USER="$1" <<'EOS'
if ! uid="$($K get users -r "${REALM}" -q username="$SEED_USER" --fields id --format csv --noquotes 2>/dev/null)"; then
    exit 1
fi
if [ -z "$uid" ]; then
    echo absent
    exit 0
fi
$K delete "users/$uid" -r "${REALM}" >/dev/null || exit 1
echo deleted
EOS
)" || return 1
    case "$(printf '%s\n' "${result}" | grep -E '^(deleted|absent)$' | tail -n1)" in
        deleted) echo "    keycloak $1" ;;
        absent) ;;
        *) return 1 ;;
    esac
}

deletion_lock_fd=""
deletion_lock_pid=""
deletion_lock_held=no
deletion_lock_dir=""

acquire_deletion_lock() {
    local fifo tries
    deletion_lock_dir="$(mktemp -d "${TMPDIR:-/tmp}/talos-cloud-deletion-lock.XXXXXX")" || return 1
    fifo="${deletion_lock_dir}/fifo"
    deletion_lock_out="${deletion_lock_dir}/out"
    deletion_lock_err="${deletion_lock_dir}/err"
    mkfifo "${fifo}" || return 1
    : >"${deletion_lock_out}"
    : >"${deletion_lock_err}"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${core_db}" -v ON_ERROR_STOP=1 -qAt \
        <"${fifo}" >"${deletion_lock_out}" 2>"${deletion_lock_err}" &
    deletion_lock_pid=$!
    exec {deletion_lock_fd}<>"${fifo}"
    printf '%s\n' \
        "SELECT pg_advisory_lock(hashtext('talos-cloud:deletion')::bigint);" \
        '\echo DEVLOCK_ACQUIRED' >&${deletion_lock_fd}
    tries=0
    while ! grep -q '^DEVLOCK_ACQUIRED$' "${deletion_lock_out}" 2>/dev/null; do
        if ! kill -0 "${deletion_lock_pid}" 2>/dev/null || [ "${tries}" -ge 120 ]; then
            exec {deletion_lock_fd}>&- 2>/dev/null || true
            deletion_lock_fd=""
            wait "${deletion_lock_pid}" 2>/dev/null || true
            deletion_lock_pid=""
            rm -f "${fifo}" "${deletion_lock_out}" "${deletion_lock_err}"
            rmdir "${deletion_lock_dir}" 2>/dev/null || true
            deletion_lock_dir=""
            return 1
        fi
        tries=$((tries + 1))
        sleep 0.25 2>/dev/null || sleep 1
    done
    deletion_lock_held=yes
    return 0
}

release_deletion_lock() {
    if [ -n "${deletion_lock_pid:-}" ]; then
        if [ -n "${deletion_lock_fd:-}" ]; then
            printf '%s\n' \
                "SELECT pg_advisory_unlock(hashtext('talos-cloud:deletion')::bigint);" \
                '\q' >&${deletion_lock_fd} 2>/dev/null || true
            exec {deletion_lock_fd}>&- 2>/dev/null || true
        fi
        wait "${deletion_lock_pid}" 2>/dev/null || true
    fi
    if [ -n "${deletion_lock_dir:-}" ]; then
        rm -f "${deletion_lock_dir}/fifo" "${deletion_lock_dir}/out" "${deletion_lock_dir}/err"
        rmdir "${deletion_lock_dir}" 2>/dev/null || true
    fi
    deletion_lock_fd=""
    deletion_lock_pid=""
    deletion_lock_held=no
    deletion_lock_dir=""
    deletion_lock_out=""
    deletion_lock_err=""
}

deletion_blocked=""
if [ -n "${deletion_dir}" ] && [ -d "${deletion_dir}" ]; then
    if ! acquire_deletion_lock; then
        fail "could not acquire the deletion queue lock"
    fi
fi
protected_slug_hashes=""
if [ -n "${deletion_dir}" ] && [ -d "${deletion_dir}" ]; then
    for protected_file in "${deletion_dir}"/*.json; do
        [ -e "${protected_file}" ] || continue
        if ! protected_status="$(jq -r '.status // empty' "${protected_file}" 2>/dev/null)"; then
            fail "could not read deletion record ${protected_file}"
        fi
        [ "${protected_status}" = protected ] || continue
        if ! jq -e '.slugHash | type == "string" and test("^[0-9a-f]{64}$")' "${protected_file}" >/dev/null 2>&1 ||
            ! jq -e '.loginHash | type == "string" and test("^[0-9a-f]{64}$")' "${protected_file}" >/dev/null 2>&1 ||
            ! jq -e '(.emailHashes | type) == "array" and (.emailHashes | length) > 0
                and all(.emailHashes[]; type == "string" and test("^[0-9a-f]{64}$"))' "${protected_file}" >/dev/null 2>&1; then
            fail "invalid protected deletion record ${protected_file}"
        fi
        protected_slug_hashes="${protected_slug_hashes}$(jq -r '.slugHash' "${protected_file}")"$'\n'
    done
fi
if [ -n "${deletion_dir}" ] && [ -d "${deletion_dir}" ]; then
    echo "==> Account removal requests"
    for deletion_file in "${deletion_dir}"/*.json; do
        [ -e "${deletion_file}" ] || continue
        [ "$(jq -r '.status // "pending"' "${deletion_file}" 2>/dev/null || echo invalid)" = "pending" ] || continue
        deletion_due "${deletion_file}" || continue
        deletion_login="$(jq -r '.login // empty' "${deletion_file}" 2>/dev/null)"
        deletion_slug="$(jq -r '.slug // empty' "${deletion_file}" 2>/dev/null)"
        deletion_sub="$(jq -r '.sub // empty' "${deletion_file}" 2>/dev/null)"
        # The subject names the account to erase; a login can be held again by
        # a later account, so a request without a subject is never resolved.
        if ! [[ "${deletion_sub}" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
            echo "WARN: ignoring removal request without a subject: ${deletion_file}" >&2
            continue
        fi
        deletion_owner="$(forge_login "${deletion_login}")"
        if ! [[ "${deletion_slug}" =~ ^[a-z0-9][a-z0-9-]{0,57}$ ]] ||
            ! [[ "${deletion_login}" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]*$ ]] ||
            ! [[ "${deletion_owner}" =~ ^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$ ]]; then
            echo "WARN: ignoring malformed removal request ${deletion_file}" >&2
            continue
        fi
        deletion_slug_hash="$(printf '%s' "${deletion_slug}" | sha256sum | cut -d' ' -f1)"
        deletion_protected=no
        if grep -Fxq -- "${deletion_slug_hash}" <<<"${protected_slug_hashes}"; then
            deletion_protected=yes
        fi
        if [ "${deletion_protected}" = yes ]; then
            echo "WARN: protected manual deletion exists for ${deletion_login}; cancelling pending request" >&2
            deletion_blocked="${deletion_blocked}${deletion_login}"$'\n'
            mark_deletion_failed "${deletion_file}" "protected" "${deletion_login}" "${deletion_slug}" || true
            continue
        fi
        # The platform administrator owns the platform organisation, and a cached
        # token owner owns the seeder credentials; purging either breaks seeding.
        token_owner_hit=no
        case $'\n'"${cached_token_owners}"$'\n' in
            *$'\n'"${deletion_owner}"$'\n'*) token_owner_hit=yes ;;
        esac
        if [ "${deletion_login}" = "${KEYCLOAK_REALM_ADMIN_USERNAME:-}" ] ||
            [ "${token_owner_hit}" = yes ]; then
            echo "WARN: refusing to remove the platform administrator ${deletion_login}" >&2
            deletion_blocked="${deletion_blocked}${deletion_login}"$'\n'
            mark_deletion_failed "${deletion_file}" "platform-admin" "${deletion_login}" "${deletion_slug}" || true
            continue
        fi
        declared_hit=no
        if grep -Fxiq -- "${deletion_login}" <<<"${declared_logins}"; then
            declared_hit=yes
        fi
        if [ "${declared_hit}" = yes ]; then
            echo "WARN: refusing to remove the realm-declared account ${deletion_login}" >&2
            deletion_blocked="${deletion_blocked}${deletion_login}"$'\n'
            mark_deletion_failed "${deletion_file}" "declared" "${deletion_login}" "${deletion_slug}" || true
            continue
        fi
        echo "    removing ${deletion_login}"
        deletion_ok=yes
        if [ "${deletion_ok}" = yes ]; then
            keycloak_disable_user "${deletion_login}" || deletion_ok=no
        fi
        # Cancel and drain any import before erasing the places it writes to.
        if [ "${deletion_ok}" = yes ]; then
            import_cancel_drain "${deletion_slug}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            nextcloud_delete_user "${deletion_login}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            forgejo_delete_user "${deletion_owner}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            deletion_namespace="$(printf '%s' "${deletion_sub}" | tr '[:upper:]' '[:lower:]')"
            storage_delete_account "${deletion_slug}" "${deletion_namespace}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            sites_pause_sync || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            sites_drain_owner "${deletion_owner}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            sites_delete_data "${deletion_owner}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            import_delete_data "${deletion_slug}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            feedback_delete_account "${deletion_login}" "${deletion_sub}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            inbuxa_delete_account "${deletion_login}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            nextcloud_verify_absent "${deletion_login}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            tester_delete_signups "${deletion_login}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            keycloak_delete_user "${deletion_login}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            # A tester row created between the first purge and the realm
            # deletion goes too: the recorded addresses outlive the user.
            tester_delete_signups "${deletion_login}" || deletion_ok=no
        fi
        if [ "${deletion_ok}" = yes ]; then
            if ! prepare_signup_cleanup "${deletion_login}" "${deletion_slug}"; then
                echo "WARN: could not prepare sign-up cleanup for ${deletion_login}" >&2
                deletion_ok=no
            fi
        fi
        if [ "${deletion_ok}" = yes ]; then
            # Finalize the tombstone first: the history, acceptance and sign-up
            # files stay until it is durable, so a retry keeps the namespace
            # held and still has the retained addresses.
            if mark_deletion_done "${deletion_file}" "${deletion_login}" "${deletion_slug}"; then
                echo "    removed ${deletion_login}"
                rm -f "$(acceptance_file_path "${deletion_login}")" \
                    "$(emails_file_path "${deletion_login}")" 2>/dev/null || true
                cleanup_signup_request "${deletion_login}" "${deletion_slug}" ||
                    echo "WARN: could not clean up the sign-up request for ${deletion_login}" >&2
            else
                deletion_ok=no
            fi
        fi
        if [ "${deletion_ok}" = no ]; then
            deletion_blocked="${deletion_blocked}${deletion_login}"$'\n'
            echo "WARN: account removal for ${deletion_login} is incomplete; retrying next run" >&2
        fi
    done
fi

# Finish file cleanup for tombstones whose final removal was missed, and
# migrate legacy plain or unhashed deletion records to hashed tombstones.
if [ -n "${deletion_dir}" ] && [ -d "${deletion_dir}" ]; then
    for done_file in "${deletion_dir}"/*.json; do
        [ -e "${done_file}" ] || continue
        done_status="$(jq -r '.status // ""' "${done_file}" 2>/dev/null || true)"
        case "${done_status}" in
            deleted|failed) ;;
            *) continue ;;
        esac
        done_slug_hash="$(jq -r '.slugHash // empty' "${done_file}" 2>/dev/null || true)"
        done_login_hash="$(jq -r '.loginHash // empty' "${done_file}" 2>/dev/null || true)"
        done_plain_slug="$(jq -r '.slug // empty' "${done_file}" 2>/dev/null || true)"
        done_plain_login="$(jq -r '.login // empty' "${done_file}" 2>/dev/null || true)"
        done_extra='[]'
        if [ "${done_status}" = deleted ] && [ -n "${done_plain_login}" ] &&
            [[ "${done_plain_login}" =~ ^[^[:space:]]+@[^[:space:]]+$ ]]; then
            if ! done_extra="$(address_hashes_json "${done_plain_login}")"; then
                echo "WARN: could not read address history for ${done_file}; keeping it" >&2
                continue
            fi
        fi
        if ! [[ "${done_slug_hash}" =~ ^[0-9a-f]{64}$ ]] &&
            [[ "${done_plain_slug}" =~ ^[a-z0-9][a-z0-9-]{0,57}$ ]]; then
            done_slug_hash="$(printf '%s' "${done_plain_slug}" | sha256sum | cut -d' ' -f1)"
        fi
        if ! [[ "${done_login_hash}" =~ ^[0-9a-f]{64}$ ]] &&
            [[ "${done_plain_login}" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]*$ ]]; then
            done_login_hash="$(printf '%s' "${done_plain_login}" | sha256sum | cut -d' ' -f1)"
        fi
        if ! [[ "${done_slug_hash}" =~ ^[0-9a-f]{64}$ ]] ||
            ! [[ "${done_login_hash}" =~ ^[0-9a-f]{64}$ ]]; then
            echo "WARN: could not identify ${done_status} deletion record ${done_file}; keeping it" >&2
            continue
        fi
        done_base="$(basename "${done_file}")"
        if ! [[ "${done_base}" =~ ^[0-9a-f]{64}\.[0-9a-f]{16}\.json$ ]] ||
            jq -e 'has("login") or has("slug") or has("sub") or has("dueAt") or has("requestedAt")' \
                "${done_file}" >/dev/null 2>&1; then
            done_request_id="$(openssl rand -hex 8)"
            done_target="${deletion_dir}/${done_slug_hash}.${done_request_id}.json"
            if [ "${done_status}" = deleted ]; then
                if jq --arg sh "${done_slug_hash}" --arg lh "${done_login_hash}" \
                    --argjson extra "${done_extra}" \
                    '(.emailHashes // []) as $h
                     | {status: "deleted", deletedAt: (.deletedAt // 0), slugHash: $sh,
                        loginHash: $lh, emailHashes: (($h + $extra) | unique)}' \
                    "${done_file}" > "${done_target}.tmp" &&
                    chmod 600 "${done_target}.tmp" &&
                    mv "${done_target}.tmp" "${done_target}"; then
                    touch -r "${done_file}" "${done_target}" 2>/dev/null || true
                    rm -f -- "${done_file}" ||
                        echo "WARN: could not remove legacy tombstone ${done_file}" >&2
                    done_file="${done_target}"
                else
                    rm -f "${done_target}.tmp" "${done_target}"
                    echo "WARN: could not migrate tombstone ${done_file}; keeping it" >&2
                    continue
                fi
            else
                if jq --arg sh "${done_slug_hash}" --arg lh "${done_login_hash}" \
                    '{status: "failed", reason: (.reason // ""), slugHash: $sh, loginHash: $lh}' \
                    "${done_file}" > "${done_target}.tmp" &&
                    chmod 600 "${done_target}.tmp" &&
                    mv "${done_target}.tmp" "${done_target}"; then
                    touch -r "${done_file}" "${done_target}" 2>/dev/null || true
                    rm -f -- "${done_file}" ||
                        echo "WARN: could not remove legacy failed record ${done_file}" >&2
                    done_file="${done_target}"
                else
                    rm -f "${done_target}.tmp" "${done_target}"
                    echo "WARN: could not migrate failed record ${done_file}; keeping it" >&2
                    continue
                fi
            fi
        fi
        if [ "${done_status}" = deleted ]; then
            if ! rm -f "$(acceptance_file_path_hash "${done_login_hash}")" \
                "$(emails_file_path_hash "${done_login_hash}")"; then
                echo "WARN: could not finish cleanup for tombstone ${done_file}; keeping the tombstone" >&2
                continue
            fi
        fi
        # Only finalized records whose cleanup succeeded age out after 30 days.
        if [ -n "$(find "${done_file}" -maxdepth 0 -mmin +$((30 * 1440)) 2>/dev/null)" ]; then
            rm -f -- "${done_file}" 2>/dev/null ||
                echo "WARN: could not remove expired tombstone ${done_file}" >&2
        fi
    done
fi

# Reclaim erasure guards orphaned by a crash between guard commit and tombstone
# publication; only unreferenced rows older than an hour are removed.
if [ -n "${deletion_dir}" ] && [ -d "${deletion_dir}" ]; then
    guard_hashes=""
    guard_files_ok=yes
    for guard_file in "${deletion_dir}"/*.json; do
        [ -e "${guard_file}" ] || continue
        if ! guard_status="$(jq -r '.status // empty' "${guard_file}" 2>/dev/null)"; then
            guard_files_ok=no
            break
        fi
        case "${guard_status}" in
            pending|deleted|protected)
                if ! jq -e '(.emailHashes | type) == "array" and (.emailHashes | length) > 0' \
                    "${guard_file}" >/dev/null 2>&1; then
                    guard_files_ok=no
                    break
                fi
                if ! guard_list="$(jq -r '(.emailHashes // [])[]' "${guard_file}" 2>/dev/null)"; then
                    guard_files_ok=no
                    break
                fi
                while IFS= read -r guard_hash; do
                    [ -n "${guard_hash}" ] || continue
                    if ! [[ "${guard_hash}" =~ ^[0-9a-f]{64}$ ]]; then
                        guard_files_ok=no
                        break 2
                    fi
                    guard_hashes="${guard_hashes}${guard_hash}"$'\n'
                done <<<"${guard_list}"
                guard_plain_login="$(jq -r '.login // empty' "${guard_file}" 2>/dev/null || true)"
                if [ -n "${guard_plain_login}" ] &&
                    [[ "${guard_plain_login}" =~ ^[^[:space:]]+@[^[:space:]]+$ ]]; then
                    if ! guard_extra="$(address_hashes_json "${guard_plain_login}")"; then
                        guard_files_ok=no
                        break
                    fi
                    while IFS= read -r guard_hash; do
                        [ -n "${guard_hash}" ] || continue
                        guard_hashes="${guard_hashes}${guard_hash}"$'\n'
                    done < <(jq -r '.[]' <<<"${guard_extra}")
                fi
                ;;
            failed) ;;
            *) guard_files_ok=no; break ;;
        esac
    done
    if [ "${guard_files_ok}" = yes ]; then
        if ! guard_table="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
            psql -U postgres -d "${core_db}" -tAc \
            "SELECT to_regclass('public.erasure_guard') IS NOT NULL" 2>/dev/null)"; then
            echo "WARN: could not inspect erasure_guard for orphan cleanup" >&2
        elif [ "${guard_table}" = "t" ]; then
            guard_hashes="$(printf '%s' "${guard_hashes}" | sort -u)"
            guard_sql=""
            while IFS= read -r guard_hash; do
                [ -n "${guard_hash}" ] || continue
                guard_sql="${guard_sql:+${guard_sql}, }'${guard_hash}'"
            done <<<"${guard_hashes}"
            if ! "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
                psql -U postgres -d "${core_db}" -v ON_ERROR_STOP=1 -c \
                "DELETE FROM erasure_guard WHERE created_at < now() - interval '1 hour' AND NOT (email_hash = ANY(ARRAY[${guard_sql}]::text[]))" >/dev/null 2>&1; then
                echo "WARN: could not reconcile orphaned erasure guards" >&2
            fi
        fi
    else
        echo "WARN: could not read deletion records; keeping erasure guards" >&2
    fi
fi

protected_login_hashes=""
protected_email_hashes=""
if [ -n "${deletion_dir}" ] && [ -d "${deletion_dir}" ]; then
    for protected_file in "${deletion_dir}"/*.json; do
        [ -e "${protected_file}" ] || continue
        [ "$(jq -r '.status // ""' "${protected_file}" 2>/dev/null || true)" = protected ] || continue
        if ! jq -e '.slugHash | type == "string" and test("^[0-9a-f]{64}$")' "${protected_file}" >/dev/null 2>&1 ||
            ! jq -e '.loginHash | type == "string" and test("^[0-9a-f]{64}$")' "${protected_file}" >/dev/null 2>&1 ||
            ! jq -e '(.emailHashes | type) == "array" and (.emailHashes | length) > 0
                and all(.emailHashes[]; type == "string" and test("^[0-9a-f]{64}$"))' "${protected_file}" >/dev/null 2>&1; then
            fail "could not validate protected deletion record ${protected_file}"
        fi
        protected_login_hashes="${protected_login_hashes}$(jq -r '.loginHash' "${protected_file}")"$'\n'
        while IFS= read -r protected_hash; do
            [ -n "${protected_hash}" ] || continue
            protected_email_hashes="${protected_email_hashes}${protected_hash}"$'\n'
        done < <(jq -r '(.emailHashes // [])[]' "${protected_file}")
    done
fi

# --- 3. the realm's declared users exist in the live realm ------------------
#
# The realm JSON is only imported when the realm is created, so a user added to
# the template never reaches a realm that already exists. Reconciling here keeps
# the template the single place a user is declared.
echo "==> Reconciling realm users"

while IFS= read -r declared; do
    [ -n "${declared}" ] || continue
    d_user="$(jq -r '.username' <<<"${declared}")"
    d_email="$(jq -r '.email' <<<"${declared}")"
    d_pass="$(jq -r '.password' <<<"${declared}")"
    d_groups="$(jq -r '.groups | join(" ")' <<<"${declared}")"
    [ -n "${d_user}" ] && [ "${d_user}" != "null" ] || continue

    d_blocked=no
    if grep -Fxiq -- "${d_user}" <<<"${deletion_blocked}"; then
        d_blocked=yes
    fi
    d_raw_hash="$(printf '%s' "${d_user}" | sha256sum | cut -d' ' -f1)"
    d_canonical_hash="$(canonical_email_hash "${d_user}")"
    if grep -Fxq -- "${d_raw_hash}" <<<"${protected_login_hashes}" ||
        grep -Fxq -- "${d_canonical_hash}" <<<"${protected_email_hashes}"; then
        d_blocked=yes
    fi
    raw="$(keycloak_script SEED_USER="${d_user}" SEED_EMAIL="${d_email}" \
        SEED_PASS="${d_pass}" SEED_GROUPS="${d_groups}" \
        SEED_DELETION_BLOCKED="${d_blocked}" <<'EOS'
uid="$($K get users -r "${REALM}" -q username="$SEED_USER" --fields id --format csv --noquotes 2>/dev/null)"
if [ -z "$uid" ] && [ "${SEED_DELETION_BLOCKED:-no}" = "yes" ]; then
    echo skipped
    exit 0
fi
if [ -z "$uid" ]; then
    $K create users -r "${REALM}" -s username="$SEED_USER" -s email="$SEED_EMAIL" \
        -s enabled=true -s emailVerified=true \
        -s firstName=Talos -s lastName=User >/dev/null || exit 1
    $K set-password -r "${REALM}" --username "$SEED_USER" --new-password "$SEED_PASS" >/dev/null || exit 1
    echo created
else
    # A user that exists keeps the password it has: the member may have changed
    # it at /account, and resetting it each pass would undo that every minute.
    echo exists
fi

# Membership goes through the user/groups sub-resource: a groups field on the
# user itself is read-only and silently ignored.
uid="$($K get users -r "${REALM}" -q username="$SEED_USER" --fields id --format csv --noquotes)"
for g in $SEED_GROUPS; do
    gid=""
    while IFS=, read -r cand cname; do
        [ "$cname" = "$g" ] && { gid="$cand"; break; }
    done < <($K get groups -r "${REALM}" -q search="$g" --fields id,name --format csv --noquotes 2>/dev/null)
    [ -n "$gid" ] || { echo "missing group $g" >&2; exit 1; }
    $K update "users/$uid/groups/$gid" -r "${REALM}" -n >/dev/null 2>&1 || true
done
EOS
)" || fail "could not reconcile the realm user ${d_user}"

    result="$(printf '%s\n' "${raw}" | grep -E '^(created|exists|skipped)$' | tail -n1)"
    case "${result}" in
        created) echo "    created ${d_user}" ;;
        exists) echo "    exists  ${d_user}" ;;
        skipped) echo "    removed ${d_user}" ;;
        *) fail "unexpected result reconciling ${d_user}: ${raw}" ;;
    esac
done <<<"${declared_users}"

# --- 4. one Keycloak identity per user, with its OIDC subject ---------------
#
# Forgejo matches an external login on (provider, external id); the external id is
# the OIDC subject, which is the Keycloak user id. Creating the account with that
# id means the first login links instead of asking to link an existing account.
users_json="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/keycloak -- env REALM="${REALM}" bash -c '
    export HOME=/tmp
    /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1
    /opt/keycloak/bin/kcadm.sh get users -r "${REALM}" --fields id,username,email,firstName,lastName,enabled,serviceAccountClientId --format json 2>/dev/null
' | tail -n +1)"

if ! jq -e '. | type == "array"' <<<"${users_json}" >/dev/null 2>&1; then
    fail "could not read the realm's users"
fi

# A login is an address; its local part becomes a forge username, a hostname, a
# Secret name, a file path and a shell argument downstream. Only a name that is
# all of those may proceed — whichever path created the account. A service account
# is excluded by what it is: `service-account-sites-sessions` passes the pattern,
# and nothing should give it a forge account or a site.
valid_users="$(jq -c '[.[] | select(.serviceAccountClientId == null) | select(.enabled != false)
    | select((.username | split("@")[0]) | test("^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$"))]' <<<"${users_json}")"
dropped="$(jq -r --argjson kept "${valid_users}" 'length - ($kept | length)' <<<"${users_json}")"
if [ "${dropped}" -gt 0 ]; then
    echo "WARN: ${dropped} realm user(s) have a name the platform cannot serve; skipped" >&2
fi
users_json="${valid_users}"

# A due removal that failed midway is retried by the next pass; until then the
# account must not be provisioned back into the services it was just removed
# from.
if [ -n "${deletion_blocked}" ]; then
    users_json="$(jq -c --arg blocked "${deletion_blocked}" '
        ($blocked | split("\n") | map(select(. != "") | ascii_downcase)) as $b
        | [.[] | select((.username | ascii_downcase) as $u | ($b | index($u)) == null)]
    ' <<<"${users_json}")" || fail "could not exclude accounts being removed"
fi
if [ -n "${protected_login_hashes}${protected_email_hashes}" ]; then
    protected_users='[]'
    while IFS= read -r user_json; do
        [ -n "${user_json}" ] || continue
        user_name="$(jq -r '.username' <<<"${user_json}")"
        user_raw_hash="$(printf '%s' "${user_name}" | sha256sum | cut -d' ' -f1)"
        user_canonical_hash="$(canonical_email_hash "${user_name}")"
        if grep -Fxq -- "${user_raw_hash}" <<<"${protected_login_hashes}" ||
            grep -Fxq -- "${user_canonical_hash}" <<<"${protected_email_hashes}"; then
            continue
        fi
        protected_users="$(jq -c --argjson u "${user_json}" '. + [$u]' <<<"${protected_users}")"
    done < <(jq -c '.[]' <<<"${users_json}")
    users_json="${protected_users}"
fi

# Organisations declared in the realm: a `<name>-admins` group defines one. The
# platform's own organisation is left out — talos-cloud.local is served by the
# deployment, not by a repository.
declared_orgs() {
    local groups
    [ -n "${KADMIN_TOKEN:-}" ] || return 0
    groups="$(kc_all "${KADMIN}/groups")" || return 1
    jq -r '.[].name' <<<"${groups}" 2>/dev/null | grep -- '-admins$' \
        | sed 's/-admins$//' | grep -vx "${PLATFORM_NAME:-talos-cloud}" || true
}

echo "==> Accounts"
while IFS=$'\t' read -r username email subject; do
    [ -n "${username}" ] || continue
    # The forge rejects `@`, so the account is named after the address's local
    # part; the OIDC subject is what links the two, and it is the login_name.
    forge_user="${username%@*}"
    payload="$(jq -nc --argjson source "${SOURCE_ID}" --arg login "${subject}" \
        --arg user "${forge_user}" --arg email "${email}" \
        '{source_id: $source, login_name: $login, username: $user, email: $email,
          must_change_password: false, send_notify: false}')"
    code="$(api -o /dev/null -w '%{http_code}' -X POST "${FORGEJO_URL}/api/v1/admin/users" -d "${payload}")"
    case "${code}" in
        201) echo "    created ${forge_user}" ;;
        422) echo "    exists  ${forge_user}" ;;
        *) fail "creating ${forge_user} returned ${code}" ;;
    esac
done < <(jq -r '.[] | "\(.username)\t\(.email)\t\(.id)"' <<<"${users_json}")

# One hostname per user, taken from the login: the account's name is what it
# answers on, so nothing has to map a chosen login back to an address.
slugs="$(jq -r '.[].username' <<<"${users_json}" | while IFS= read -r login; do
    forge_user="${login%@*}"
    printf '%s\t%s\n' "${forge_user}" "$(slugify_name "${forge_user}")"
done)"
# The slug is the account's hostname and forge name. Two logins reduce to one
# label (`a.b` and `a_b` both give `a-b`), and they would then share one site,
# so that is refused rather than merged.
shared_slugs="$(cut -f2 <<<"${slugs}" | sort | uniq -d | paste -sd, -)"
if [ -n "${shared_slugs}" ]; then
    fail "two accounts reduce to the same namespace: ${shared_slugs} — rename one of them"
fi
# The slug leads the member's hostname, a DNS label capped at 63 characters.
long_slugs="$(cut -f2 <<<"${slugs}" | awk 'length($0) > 58' | paste -sd, -)"
if [ -n "${long_slugs}" ]; then
    fail "these accounts' names leave no room for a hostname label: ${long_slugs}"
fi
redirects="$(while IFS=$'\t' read -r user slug; do printf "https://%s.${TALOS_CLOUD_DOMAIN}/admin/\n" "${slug}"; done <<<"${slugs}" | paste -sd, -)"

# --- 4b. one organisation per user, administered by that user ---------------
#
# Forgejo shares one namespace between users and organisations, so an org cannot
# carry the user's own name; it takes a suffix. The user owns it and administers
# it — instance administration stays with the operator.
echo "==> Organizations"
while IFS=$'\t' read -r member slug; do
    [ -n "${member}" ] || continue
    org="${member}-org"
    if [ "$(api -o /dev/null -w '%{http_code}' "${FORGEJO_URL}/api/v1/orgs/${org}")" = "200" ]; then
        echo "    current ${org}"
        continue
    fi
    code="$(api -o /dev/null -w '%{http_code}' -X POST \
        "${FORGEJO_URL}/api/v1/admin/users/${member}/orgs" \
        -d "$(jq -nc --arg o "${org}" '{username: $o, visibility: "private"}')")"
    case "${code}" in
        201|200) echo "    created ${org}" ;;
        *) fail "creating the organisation ${org} returned ${code}" ;;
    esac
done <<<"${slugs}"


# --- 5. the account console needs the default role ------------------------
#
# The account REST API requires the account client's roles, which reach a user
# through the realm's default role. An imported realm leaves that composite
# empty, so the console loads and then fails every call with 401.
usernames="$(jq -r '[.[].username] | join(" ")' <<<"${users_json}")"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/keycloak -- bash -c "
    export HOME=/tmp
    K=/opt/keycloak/bin/kcadm.sh
    \$K config credentials --server http://localhost:8080 --realm master \
        --user \"\$KC_BOOTSTRAP_ADMIN_USERNAME\" --password \"\$KC_BOOTSTRAP_ADMIN_PASSWORD\" >/dev/null 2>&1
    \$K add-roles -r "${REALM}" --rname default-roles-${REALM} --cclientid account \
        --rolename view-profile --rolename manage-account --rolename view-applications \
        --rolename view-consent --rolename manage-consent --rolename manage-account-links \
        --rolename view-groups --rolename delete-account >/dev/null 2>&1 || true
    for u in ${usernames}; do
        \$K add-roles -r "${REALM}" --uusername \"\$u\" --rolename default-roles-${REALM} >/dev/null 2>&1 || true
    done
" || true
echo "==> default role wired for ${usernames}"

# --- 6. the scopes the account console signs its token with ----------------
#
# `roles` too: without it the access token carries no role claims, and the
# console's profile call answers 403 even though the user holds the roles. The
# two account clients keep whatever scopes existed at import time, which is why
# they have to be attached explicitly here.
# The kcadm calls name talos-cloud literally; the startup guard above keeps REALM
# equal to it, so no run reaches a second realm.
kadmin_token() {
    curl -sS -X POST "${AUTH_ORIGIN}/realms/master/protocol/openid-connect/token" \
        -d client_id=admin-cli -d "username=${KEYCLOAK_ADMIN_USERNAME}" \
        -d "password=${KEYCLOAK_ADMIN_PASSWORD}" -d grant_type=password 2>/dev/null |
        jq -r '.access_token // empty'
}
KADMIN_TOKEN="$(kadmin_token)"
if [ -n "${KADMIN_TOKEN}" ]; then
    kc() { curl -sS -H "Authorization: Bearer ${KADMIN_TOKEN}" -H 'Content-Type: application/json' "$@"; }
    KADMIN="${AUTH_ORIGIN}/admin/realms/${REALM}"

    # Keycloak answers one page of a list unless asked for the next. Reading every
    # page keeps an organisation past the first one declared and seeded, not just
    # mapped.
    kc_all() {
        local path="$1" first=0 page out='[]' detail
        while :; do
            page="$(kc "${path}?briefRepresentation=true&first=${first}&max=200")" || return 1
            if ! jq -e 'type == "array"' <<<"${page}" >/dev/null 2>&1; then
                detail="$(jq -r 'if type == "object" then (.error_description // .error // .errorMessage // "an error object") else "a non-array body" end' <<<"${page}" 2>/dev/null || true)"
                echo "the Keycloak admin API refused ${path} (${detail:-an unreadable response})" >&2
                return 1
            fi
            out="$(jq -c --argjson page "${page}" '. + $page' <<<"${out}")" || return 1
            if [ "$(jq 'length' <<<"${page}")" -lt 200 ]; then break; fi
            first=$((first + 200))
        done
        printf '%s\n' "${out}"
    }

    # Attach scopes the realm has, by id.
    keycloak_attach_default_scopes() {
        local client_uuid="$1" scope sid status rc=0
        [ -n "${client_uuid}" ] || return 0
        shift
        for scope in "$@"; do
            sid="$(kc "${KADMIN}/client-scopes" |
                jq -r --arg n "${scope}" '.[] | select(.name==$n) | .id // empty' 2>/dev/null || true)"
            if [ -z "${sid}" ]; then
                echo "    WARN: client scope ${scope} is missing; not attached to ${client_uuid}" >&2
                rc=1
                continue
            fi
            status="$(kc -o /dev/null -w '%{http_code}' -X PUT \
                "${KADMIN}/clients/${client_uuid}/default-client-scopes/${sid}" 2>/dev/null || true)"
            if [[ "${status}" != 2?? ]]; then
                echo "    WARN: attaching ${scope} to client ${client_uuid} answered ${status}" >&2
                rc=1
            fi
        done
        return "${rc}"
    }

    if [ -z "$(kc "${KADMIN}/client-scopes" | jq -r '.[] | select(.name=="roles") | .id')" ]; then
        kc -X POST "${KADMIN}/client-scopes" -o /dev/null -d '{"name":"roles","protocol":"openid-connect","attributes":{"include.in.token.scope":"true","display.on.consent.screen":"false"}}'
        rid="$(kc "${KADMIN}/client-scopes" | jq -r '.[] | select(.name=="roles") | .id')"
        kc -X POST "${KADMIN}/client-scopes/${rid}/protocol-mappers/models" -o /dev/null -d '{"name":"realm roles","protocol":"openid-connect","protocolMapper":"oidc-usermodel-realm-role-mapper","config":{"claim.name":"realm_access.roles","jsonType.label":"String","multivalued":"true","id.token.claim":"false","access.token.claim":"true","userinfo.token.claim":"false"}}'
        kc -X POST "${KADMIN}/client-scopes/${rid}/protocol-mappers/models" -o /dev/null -d '{"name":"client roles","protocol":"openid-connect","protocolMapper":"oidc-usermodel-client-role-mapper","config":{"claim.name":"resource_access.${client_id}.roles","jsonType.label":"String","multivalued":"true","id.token.claim":"false","access.token.claim":"true","userinfo.token.claim":"false"}}'
        echo "    created the roles client scope"
    fi

    if [ -z "$(kc "${KADMIN}/client-scopes" | jq -r '.[] | select(.name=="openid") | .id')" ]; then
        openid_status="$(kc -o /dev/null -w '%{http_code}' -X POST "${KADMIN}/client-scopes" \
            -d '{"name":"openid","protocol":"openid-connect","attributes":{"include.in.token.scope":"true","display.on.consent.screen":"false"}}' 2>/dev/null || true)"
        if [[ "${openid_status}" == 2?? ]]; then
            echo "    created the openid client scope"
        else
            echo "    WARN: creating the openid client scope answered ${openid_status}" >&2
        fi
    fi

    for client in account account-console; do
        cid="$(kc "${KADMIN}/clients?clientId=${client}" | jq -r '.[0].id // empty')"
        [ -n "${cid}" ] || continue
        keycloak_attach_default_scopes "${cid}" roles profile email || true
    done

    echo "==> account console scopes attached"
else
    echo "WARN: could not reach the Keycloak admin API; account console scopes not reconciled" >&2
fi

# --- 7. the oauth2-proxy client, for the admin panels ---------------------
# Proxy gate shares this client; callback is added.
# Reuse its secret when env omits it.
if [ -n "${KADMIN_TOKEN:-}" ]; then
    panel_id="$(kc "${KADMIN}/clients?clientId=oauth2-proxy" | jq -r '.[0].id // empty')"
    panel_secret="${OAUTH2_PROXY_CLIENT_SECRET:-}"
    if [ -z "${panel_secret}" ] && [ -n "${panel_id}" ]; then
        panel_secret="$(kc "${KADMIN}/clients/${panel_id}/client-secret" |
            jq -r '.value // empty' 2>/dev/null || true)"
    fi
    if [ -z "${panel_secret}" ]; then
        panel_secret="$(secret_value oauth2-proxy-secrets client-secret)"
    fi
    if [ -z "${panel_secret}" ]; then
        echo "    WARN: oauth2-proxy client secret is unavailable; leaving the client alone" >&2
    else
        # One front-channel URL per client, and both proxies share this one: it names
        # a page here that iframes each proxy sign-out endpoint.
        panel_body="$(jq -nc --arg secret "${panel_secret}" --arg domain "${TALOS_CLOUD_DOMAIN}" '{
            clientId: "oauth2-proxy", name: "Admin panels", enabled: true,
            protocol: "openid-connect", publicClient: false, secret: $secret,
            standardFlowEnabled: true, directAccessGrantsEnabled: false,
            redirectUris: ["https://garage.\($domain)/oauth2/callback",
                           "https://traefik.\($domain)/oauth2/callback",
                           "https://mail-admin.\($domain)/oauth2/callback"],
            webOrigins: ["https://garage.\($domain)", "https://traefik.\($domain)",
                         "https://mail-admin.\($domain)"],
            defaultClientScopes: ["profile", "email", "groups", "roles"],
            attributes: {
                "frontchannel.logout.url": "https://\($domain)/sso/signout"
            },
            protocolMappers: [{
                name: "audience", protocol: "openid-connect",
                protocolMapper: "oidc-audience-mapper",
                config: {"included.custom.audience": "oauth2-proxy",
                         "id.token.claim": "true", "access.token.claim": "true"}
            }]
        }')"
        if [ -z "${panel_id}" ]; then
            panel_status="$(kc -o /dev/null -w '%{http_code}' -X POST "${KADMIN}/clients" \
                -d "${panel_body}" 2>/dev/null || true)"
            if [[ "${panel_status}" == 2?? ]]; then
                echo "    created the oauth2-proxy client"
            else
                echo "    WARN: creating the oauth2-proxy client answered ${panel_status}" >&2
            fi
        else
            panel_status="$(kc -o /dev/null -w '%{http_code}' -X PUT "${KADMIN}/clients/${panel_id}" \
                -d "${panel_body}" 2>/dev/null || true)"
            if [[ "${panel_status}" == 2?? ]]; then
                echo "    oauth2-proxy client current"
            else
                echo "    WARN: updating the oauth2-proxy client answered ${panel_status}" >&2
            fi
        fi
    fi
fi

# --- 7b. the Inbuxa console and seeder clients -----------------------------
# Console: public PKCE. Seeder: service account.
# Both add the inbuxa audience; secret is published.
if [ -n "${KADMIN_TOKEN:-}" ]; then
    console_id="$(kc "${KADMIN}/clients?clientId=inbuxa-admin" | jq -r '.[0].id // empty')"
    console_body="$(jq -nc --arg domain "${TALOS_CLOUD_DOMAIN}" '{
        clientId: "inbuxa-admin", name: "Inbuxa Admin", enabled: true,
        protocol: "openid-connect", publicClient: true,
        standardFlowEnabled: true, directAccessGrantsEnabled: false,
        redirectUris: ["https://mail-admin.\($domain)/oauth/callback"],
        webOrigins: ["https://mail-admin.\($domain)"],
        attributes: {
            "pkce.code.challenge.method": "S256",
            "post.logout.redirect.uris": "https://mail-admin.\($domain)/##https://mail-admin.\($domain)/*"
        },
        defaultClientScopes: ["profile", "email", "groups", "openid", "offline_access"],
        protocolMappers: [{
            name: "audience", protocol: "openid-connect",
            protocolMapper: "oidc-audience-mapper",
            config: {"included.custom.audience": "inbuxa",
                     "id.token.claim": "true", "access.token.claim": "true"}
        }]
    }')"
    if [ -z "${console_id}" ]; then
        console_status="$(kc -o /dev/null -w '%{http_code}' -X POST "${KADMIN}/clients" \
            -d "${console_body}" 2>/dev/null || true)"
        if [[ "${console_status}" == 2?? ]]; then
            console_id="$(kc "${KADMIN}/clients?clientId=inbuxa-admin" | jq -r '.[0].id // empty')"
            if [ -n "${console_id}" ]; then
                echo "    created the inbuxa-admin client"
            else
                echo "    WARN: the inbuxa-admin client is unreadable after creation" >&2
            fi
        else
            echo "    WARN: creating the inbuxa-admin client answered ${console_status}" >&2
        fi
    else
        console_status="$(kc -o /dev/null -w '%{http_code}' -X PUT "${KADMIN}/clients/${console_id}" \
            -d "${console_body}" 2>/dev/null || true)"
        if [[ "${console_status}" == 2?? ]]; then
            echo "    inbuxa-admin client current"
        else
            echo "    WARN: updating the inbuxa-admin client answered ${console_status}" >&2
        fi
    fi
    keycloak_attach_default_scopes "${console_id}" profile email groups openid offline_access ||
        echo "    WARN: the inbuxa-admin default scopes are incomplete" >&2

    seeder_id="$(kc "${KADMIN}/clients?clientId=inbuxa-seeder" | jq -r '.[0].id // empty')"
    seeder_body="$(jq -nc --arg domain "${TALOS_CLOUD_DOMAIN}" '{
        clientId: "inbuxa-seeder", name: "Inbuxa seeder", enabled: true,
        protocol: "openid-connect", publicClient: false,
        serviceAccountsEnabled: true, standardFlowEnabled: false,
        directAccessGrantsEnabled: false,
        defaultClientScopes: ["openid", "email", "profile"],
        protocolMappers: [{
            name: "audience", protocol: "openid-connect",
            protocolMapper: "oidc-audience-mapper",
            config: {"included.custom.audience": "inbuxa",
                     "id.token.claim": "true", "access.token.claim": "true"}
        }, {
            name: "service account address", protocol: "openid-connect",
            protocolMapper: "oidc-hardcoded-claim-mapper",
            config: {"claim.name": "upn",
                     "claim.value": "service-account-inbuxa-seeder@\($domain)",
                     "jsonType.label": "String",
                     "id.token.claim": "true", "access.token.claim": "true",
                     "userinfo.token.claim": "true"}
        }]
    }')"
    if [ -z "${seeder_id}" ]; then
        seeder_status="$(kc -o /dev/null -w '%{http_code}' -X POST "${KADMIN}/clients" \
            -d "${seeder_body}" 2>/dev/null || true)"
        if [[ "${seeder_status}" == 2?? ]]; then
            seeder_id="$(kc "${KADMIN}/clients?clientId=inbuxa-seeder" | jq -r '.[0].id // empty')"
            if [ -n "${seeder_id}" ]; then
                echo "    created the inbuxa-seeder client"
            else
                echo "    WARN: the inbuxa-seeder client is unreadable after creation" >&2
            fi
        else
            echo "    WARN: creating the inbuxa-seeder client answered ${seeder_status}" >&2
        fi
    else
        seeder_status="$(kc -o /dev/null -w '%{http_code}' -X PUT "${KADMIN}/clients/${seeder_id}" \
            -d "${seeder_body}" 2>/dev/null || true)"
        if [[ "${seeder_status}" == 2?? ]]; then
            echo "    inbuxa-seeder client current"
        else
            echo "    WARN: updating the inbuxa-seeder client answered ${seeder_status}" >&2
        fi
    fi
    keycloak_attach_default_scopes "${seeder_id}" openid email profile ||
        echo "    WARN: the inbuxa-seeder default scopes are incomplete" >&2

    if [ -n "${seeder_id}" ]; then
        seeder_secret="$(kc "${KADMIN}/clients/${seeder_id}/client-secret" |
            jq -r '.value // empty' 2>/dev/null || true)"
        if [ -n "${seeder_secret}" ]; then
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic inbuxa-seeder \
                --from-literal=client-id=inbuxa-seeder \
                --from-literal=client-secret="${seeder_secret}" \
                --from-literal=issuer="${ISSUER}" \
                --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
            echo "    inbuxa-seeder secret current"
        else
            echo "    WARN: could not read the inbuxa-seeder client secret" >&2
        fi
    else
        echo "    WARN: the inbuxa-seeder client is unavailable; its secret was not stored" >&2
    fi
fi

# --- 8. the CMS signs in at the identity provider ---------------------------
#
# The CMS is a client of the realm, not of the forge: signing out then ends the
# provider session silently (we hold its ID token) and no forge session is
# involved. The site server keeps the client secret and does the exchange; the
# browser only ever sees this platform's own session.
echo "==> CMS client"
# A branch instance is the cluster's, not this list's: its namespace is up for as
# long as someone is looking at it, and its hosts sign in on the same client.
QA_HOSTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/qa-hosts.sh"
qa_ok=yes
if ! qa_slugs="$("${KUBECTL[@]}" get namespaces -l "${TALOS_CLOUD_DOMAIN}/qa" \
    -o jsonpath="{range .items[*]}{.metadata.labels.${TALOS_CLOUD_DOMAIN_RE}/qa}{\"\\n\"}{end}" 2>/dev/null)"; then
    echo "WARN: cannot read the branch instances; leaving the CMS client as it is" >&2
    qa_slugs=""
    qa_ok=no
fi

# A refused org group list must stop the pass, not
# rewrite the CMS client without org callbacks.
org_client_names=""
if [ -n "${KADMIN_TOKEN:-}" ]; then
    org_client_names="$(declared_orgs)" ||
        fail "could not read the organisation groups from Keycloak; the CMS client left unchanged"
fi
cms_callbacks="$({
    while IFS=$'\t' read -r user slug; do
        printf "https://%s.${TALOS_CLOUD_DOMAIN}/admin/auth/callback\n" "${slug}"
    done <<<"${slugs}"
    while IFS= read -r org; do
        [ -n "${org}" ] && printf "https://%s.${TALOS_CLOUD_DOMAIN}/admin/auth/callback\n" "$(slugify_name "${org}")"
    done <<<"${org_client_names}"
    printf "https://${TALOS_CLOUD_DOMAIN}/admin/auth/callback\n"
    printf "https://www.${TALOS_CLOUD_DOMAIN}/admin/auth/callback\n"
    # The portal's own sign-in: one client for the platform, so the popup on the
    # marketing site and the CMS share a session and a back-channel URL.
    printf "https://${TALOS_CLOUD_DOMAIN}/login/callback\n"
    printf "https://www.${TALOS_CLOUD_DOMAIN}/login/callback\n"
    printf '%s\n' "${qa_slugs}" | "${QA_HOSTS}" admin
    printf '%s\n' "${qa_slugs}" | "${QA_HOSTS}" login
} | paste -sd, -)"

logout_hosts="$({
    printf "https://${TALOS_CLOUD_DOMAIN}/\nhttps://www.${TALOS_CLOUD_DOMAIN}/\n"
    while IFS=$'\t' read -r user slug; do
        printf "https://%s.${TALOS_CLOUD_DOMAIN}/\n" "${slug}"
    done <<<"${slugs}"
    while IFS= read -r org; do
        [ -n "${org}" ] && printf "https://%s.${TALOS_CLOUD_DOMAIN}/\n" "$(slugify_name "${org}")"
    done <<<"${org_client_names}"
    printf '%s\n' "${qa_slugs}" | "${QA_HOSTS}" logout
} | sort -u | paste -sd'#' - | sed 's/#/##/g')"

if [ -n "${KADMIN_TOKEN:-}" ] && [ "${qa_ok}" = yes ]; then
    cms_client_body="$(jq -nc --arg r "${cms_callbacks}" --arg l "${logout_hosts}" --arg domain "${TALOS_CLOUD_DOMAIN}" '{
        clientId: "sites", name: "Sites CMS", enabled: true,
        protocol: "openid-connect", publicClient: false, secret: null,
        standardFlowEnabled: true, directAccessGrantsEnabled: false,
        redirectUris: ($r | split(",")),
        attributes: {
            "post.logout.redirect.uris": $l,
            "backchannel.logout.url": "https://\($domain)/admin/auth/backchannel",
            "backchannel.logout.session.required": "true"
        },
        defaultClientScopes: ["profile", "email", "groups"]
    }' | jq 'del(.secret)')"

    cms_client_uuid="$(kc "${KADMIN}/clients?clientId=sites" | jq -r '.[0].id // empty')"
    if [ -z "${cms_client_uuid}" ]; then
        kc -o /dev/null -X POST "${KADMIN}/clients" -d "${cms_client_body}"
        cms_client_uuid="$(kc "${KADMIN}/clients?clientId=sites" | jq -r '.[0].id')"
        echo "    created the sites client"
    else
        kc -o /dev/null -X PUT "${KADMIN}/clients/${cms_client_uuid}" -d "${cms_client_body}"
    fi

    cms_secret="$(kc "${KADMIN}/clients/${cms_client_uuid}/client-secret" | jq -r '.value // empty')"
    cookie_secret="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret decap-oauth \
        -o jsonpath='{.data.cookie-secret}' 2>/dev/null | base64 -d 2>/dev/null || true)"
    [ -n "${cookie_secret}" ] || cookie_secret="$(openssl rand -base64 32 | tr -d '\n')"
    if [ -n "${cms_secret}" ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic decap-oauth \
            --from-literal=kc-client-id=sites \
            --from-literal=kc-client-secret="${cms_secret}" \
            --from-literal=cookie-secret="${cookie_secret}" \
            --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
        echo "==> CMS client ready ($(tr '#' '\n' <<<"${logout_hosts}" | grep -c .) hosts)"
    else
        echo "    could not read the client secret; the CMS will not sign in"
    fi
fi

# --- 8b. the session service -----------------------------------------------
#
# The portal signs a person out without a browser by asking this service, so it
# holds the one credential that can end a provider session. Nothing else in the
# cluster reaches it, and it reaches nothing but the provider.
if [ -n "${KADMIN_TOKEN:-}" ]; then
    sessions_id="$(kc "${KADMIN}/clients?clientId=sites-sessions" | jq -r '.[0].id // empty')"
    if [ -z "${sessions_id}" ]; then
        kc -o /dev/null -X POST "${KADMIN}/clients" -d "$(jq -nc '{
            clientId: "sites-sessions", name: "Sites sessions", enabled: true,
            protocol: "openid-connect", publicClient: false,
            serviceAccountsEnabled: true, standardFlowEnabled: false,
            directAccessGrantsEnabled: true
        }')"
        sessions_id="$(kc "${KADMIN}/clients?clientId=sites-sessions" | jq -r '.[0].id')"
        echo "    created the sessions client"
    fi

    # Checking a current password is a password grant through this client, so an
    # existing realm needs the grant switched on too.
    sessions_client="$(kc "${KADMIN}/clients/${sessions_id}")"
    if [ -z "${sessions_client}" ] || ! jq -e '.id' <<<"${sessions_client}" >/dev/null 2>&1; then
        echo "    WARN: could not read the sessions client; direct access grants not reconciled" >&2
    elif [ "$(jq -r '.directAccessGrantsEnabled // false' <<<"${sessions_client}")" != "true" ]; then
        kc -o /dev/null -X PUT "${KADMIN}/clients/${sessions_id}" \
            -d "$(jq '.directAccessGrantsEnabled = true' <<<"${sessions_client}")"
        granted="$(kc "${KADMIN}/clients/${sessions_id}" | jq -r '.directAccessGrantsEnabled // false' 2>/dev/null || true)"
        if [ "${granted}" = "true" ]; then
            echo "    enabled direct access grants on the sessions client"
        else
            echo "    WARN: the sessions client direct access grants could not be enabled" >&2
        fi
    fi

    # Keycloak 26.8 accepts an admin token only when it carries the built-in
    # `kc-admin-api` scope: the scope and the audience come from it together.
    admin_scope="$(kc "${KADMIN}/client-scopes" | jq -r '.[] | select(.name=="kc-admin-api") | .id // empty')"
    if [ -n "${admin_scope}" ]; then
        kc -o /dev/null -X PUT "${KADMIN}/clients/${sessions_id}/default-client-scopes/${admin_scope}"
    else
        echo "    WARN: this identity provider has no kc-admin-api scope; the session service cannot administer it" >&2
    fi

    # A token carries a client role only through the `roles` scope.
    roles_scope="$(kc "${KADMIN}/client-scopes" | jq -r '.[] | select(.name=="roles") | .id // empty')"
    if [ -n "${roles_scope}" ]; then
        kc -o /dev/null -X PUT "${KADMIN}/clients/${sessions_id}/default-client-scopes/${roles_scope}"
    fi

    sa_user="$(kc "${KADMIN}/clients/${sessions_id}/service-account-user" | jq -r '.id // empty')"
    realm_mgmt="$(kc "${KADMIN}/clients?clientId=realm-management" | jq -r '.[0].id // empty')"
    if [ -n "${sa_user}" ] && [ -n "${realm_mgmt}" ]; then
        # The whole role, not a summary: the mapping endpoint wants its container.
        role_json="$(kc "${KADMIN}/clients/${realm_mgmt}/roles/manage-users")"
        if [ -n "${role_json}" ] && [ "${role_json}" != "null" ]; then
            # Idempotent: the mapping endpoint accepts the same role twice.
            kc -o /dev/null -X POST "${KADMIN}/users/${sa_user}/role-mappings/clients/${realm_mgmt}" \
                -d "[${role_json}]"
        fi
        mapped="$(kc "${KADMIN}/users/${sa_user}/role-mappings/clients/${realm_mgmt}" |
            jq -r '[.[].name] | index("manage-users") // "missing"')"
        [ "${mapped}" = "missing" ] &&
            echo "    WARN: the session service was not granted manage-users" >&2
    fi

    sessions_secret="$(kc "${KADMIN}/clients/${sessions_id}/client-secret" | jq -r '.value // empty')"
    stored_sessions="$(secret_value sites-sessions token)"
    sessions_token="${stored_sessions:-$(openssl rand -hex 32)}"
    if [ -n "${sessions_secret}" ]; then
        previous="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-sessions \
            -o jsonpath='{.data.client-secret}' 2>/dev/null | base64 -d 2>/dev/null || true)"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-sessions \
            --from-literal=client-id=sites-sessions \
            --from-literal=client-secret="${sessions_secret}" \
            --from-literal=token="${sessions_token}" \
            --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
        if [ "${previous}" != "${sessions_secret}" ]; then
            # `sites` reads FORGE_TOKEN and USERS from the sites-sync secret, which
            # this script creates further down: on a fresh cluster a restart here
            # would only wait out its timeout. A secret of an older shape is
            # reconciled before a restart is worth waiting on.
            workloads=(sites-sessions)
            if secret_exists_in_cluster sites-sync &&
                [ -n "$(secret_value sites-sync forge-token)" ] &&
                [ -n "$(secret_value sites-sync users)" ]; then
                workloads+=(sites)
            fi
            for workload in "${workloads[@]}"; do
                restart_workload "$workload"
            done
            echo "==> the session service restarted with its credential"
        fi
        # Whatever changed on the client, the pod reads it at boot: one annotation
        # is a cheaper, honest roll than trusting a cached token to expire.
        if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites-sessions >/dev/null 2>&1; then
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment sites-sessions --type merge -p \
                "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-sessions-hash\":\"$(printf '%s' "${sessions_secret}${sessions_token}" | sha256sum | cut -c1-16)\"}}}}}" >/dev/null
        fi
    else
        echo "    could not read the sessions client secret; sign-out will fall back to the provider" >&2
    fi
fi

# --- 8c. external identity providers -----------------------------------------
#
# The providers a member signs up and signs in with. The portal read the same
# catalogue from `sites-social` and ran the exchange at sign-up; here it becomes
# Keycloak identity providers, so signing in with the provider opens the account
# the seeder linked. A provider only links an existing account — the login page
# creates nobody — and Keycloak's auto-link refuses an unverified email. The
# catalogue's emailVerification is that policy: a provider that only shares
# verified addresses is trusted; a claim-carrying provider must assert one.
#
# Local has no third-party OAuth applications: a stub realm on this Keycloak
# plays every provider, so the buttons and the link work end to end.
social_json="$(secret_value sites-social providers)"
if [ -n "${social_json}" ] && [ -n "${KADMIN_TOKEN:-}" ]; then
    echo "==> Social identity providers"
    social_flow="talos-cloud social login"
    social_flow_path="${social_flow// /%20}"

    if ! kc "${KADMIN}/authentication/flows" | jq -e --arg n "${social_flow}" \
        'any(.[]; .alias == $n)' >/dev/null 2>&1; then
        kc -f -o /dev/null -X POST "${KADMIN}/authentication/flows" -d "$(jq -nc --arg a "${social_flow}" '{
            alias: $a,
            description: "Link an existing account to a verified external identity",
            providerId: "basic-flow", topLevel: true, builtIn: false
        }')" || echo "    WARN: could not create the ${social_flow} flow" >&2
        echo "    created the ${social_flow} flow"
    fi
    # Reconciled every run: a pass that stopped after creating the flow would
    # otherwise leave its authenticators missing or disabled, and the providers
    # would point at a flow that links nobody.
    flow_executions="$(kc "${KADMIN}/authentication/flows/${social_flow_path}/executions" 2>/dev/null || true)"
    for authenticator in idp-detect-existing-broker-user idp-auto-link; do
        if ! jq -e --arg p "${authenticator}" 'any(.[]; (.providerId // "") == $p)' \
            <<<"${flow_executions}" >/dev/null 2>&1; then
            kc -f -o /dev/null -X POST \
                "${KADMIN}/authentication/flows/${social_flow_path}/executions/execution" \
                -d "$(jq -nc --arg p "${authenticator}" '{provider: $p}')" ||
                echo "    WARN: could not add ${authenticator} to the ${social_flow} flow" >&2
        fi
    done
    flow_executions="$(kc "${KADMIN}/authentication/flows/${social_flow_path}/executions" 2>/dev/null || true)"
    while IFS=$'\t' read -r execution_id authenticator requirement; do
        [ -n "${execution_id}" ] || continue
        [ "${requirement}" = "REQUIRED" ] && continue
        kc -f -o /dev/null -X PUT "${KADMIN}/authentication/flows/${social_flow_path}/executions" \
            -d "$(jq -nc --arg id "${execution_id}" '{id: $id, requirement: "REQUIRED"}')" ||
            echo "    WARN: could not require ${authenticator} in the ${social_flow} flow" >&2
    done < <(jq -r '.[] | select((.providerId // "") == "idp-detect-existing-broker-user" or (.providerId // "") == "idp-auto-link") | "\(.id)\t\(.providerId)\t\(.requirement // "")"' <<<"${flow_executions}" 2>/dev/null || true)
    # A provider pointing at a missing or half-built flow breaks every sign-in
    # through it: configure providers only once both steps are in place.
    flow_executions="$(kc "${KADMIN}/authentication/flows/${social_flow_path}/executions" 2>/dev/null || true)"
    if jq -e '
        ([.[] | select((.providerId // "") == "idp-detect-existing-broker-user" and .requirement == "REQUIRED")] | length) == 1
        and ([.[] | select((.providerId // "") == "idp-auto-link" and .requirement == "REQUIRED")] | length) == 1
    ' <<<"${flow_executions}" >/dev/null 2>&1; then
        flow_ready=yes
    else
        flow_ready=no
        echo "    WARN: the ${social_flow} flow is incomplete; identity providers left unchanged" >&2
    fi

    stub_realm="$(jq -r '.stub.realm // empty' <<<"${social_json}")"
    if [ -n "${stub_realm}" ]; then
        stub_admin="${AUTH_ORIGIN}/admin/realms/${stub_realm}"
        if [ "$(kc -o /dev/null -w '%{http_code}' "${stub_admin}")" != "200" ]; then
            kc -f -o /dev/null -X POST "${AUTH_ORIGIN}/admin/realms" -d "$(jq -nc --arg r "${stub_realm}" '{
                realm: $r, enabled: true, displayName: "Talos Cloud social stub",
                loginWithEmailAllowed: true, duplicateEmailsAllowed: false,
                registrationAllowed: false, sslRequired: "external"
            }')" || echo "    WARN: could not create the ${stub_realm} stub realm" >&2
            echo "    created the ${stub_realm} stub realm"
        fi
        stub_client_id="$(jq -r '.stub.clientId' <<<"${social_json}")"
        stub_client_secret="$(jq -r '.stub.clientSecret' <<<"${social_json}")"
        stub_redirects="$(jq -c \
            --arg base "https://${TALOS_CLOUD_DOMAIN}" \
            --arg www "https://www.${TALOS_CLOUD_DOMAIN}" \
            --arg broker "${AUTH_ORIGIN}/realms/${REALM}/broker" '
            [ .aliases[] as $a |
                "\($base)/signup/oidc/\($a)/callback",
                "\($www)/signup/oidc/\($a)/callback",
                "\($broker)/\($a)/endpoint" ]' <<<"${social_json}")"
        stub_client="$(jq -nc \
            --arg id "${stub_client_id}" --arg secret "${stub_client_secret}" \
            --argjson redirects "${stub_redirects}" '{
                clientId: $id, name: "Talos Cloud sign-up and sign-in", enabled: true,
                protocol: "openid-connect", publicClient: false, secret: $secret,
                standardFlowEnabled: true, directAccessGrantsEnabled: false,
                redirectUris: $redirects,
                defaultClientScopes: ["profile", "email"]
            }')"
        stub_client_uuid="$(kc "${stub_admin}/clients?clientId=${stub_client_id}" |
            jq -r '.[0].id // empty' 2>/dev/null || true)"
        if [ -z "${stub_client_uuid}" ]; then
            kc -f -o /dev/null -X POST "${stub_admin}/clients" -d "${stub_client}" ||
                echo "    WARN: could not create the stub client" >&2
        else
            kc -f -o /dev/null -X PUT "${stub_admin}/clients/${stub_client_uuid}" \
                -d "$(jq -c --arg id "${stub_client_uuid}" '. + {id: $id}' <<<"${stub_client}")" ||
                echo "    WARN: could not update the stub client" >&2
        fi
        while IFS=$'\t' read -r stub_email stub_name stub_password; do
            [ -n "${stub_email}" ] || continue
            stub_query="$(jq -rn --arg v "${stub_email}" '$v | @uri')"
            stub_uid="$(kc "${stub_admin}/users?username=${stub_query}&exact=true" |
                jq -r '.[0].id // empty' 2>/dev/null || true)"
            if [ -z "${stub_uid}" ]; then
                read -r stub_first stub_rest <<<"$(printf '%s' "${stub_name}" | tr -s '[:space:]' ' ')"
                kc -f -o /dev/null -X POST "${stub_admin}/users" -d "$(jq -nc \
                    --arg u "${stub_email}" --arg e "${stub_email}" \
                    --arg f "${stub_first}" --arg l "${stub_rest}" '{
                        username: $u, email: $e, enabled: true, emailVerified: true,
                        firstName: $f, lastName: $l
                    }')" || echo "    WARN: could not create stub user ${stub_email}" >&2
                stub_uid="$(kc "${stub_admin}/users?username=${stub_query}&exact=true" |
                    jq -r '.[0].id // empty' 2>/dev/null || true)"
                [ -n "${stub_uid}" ] && echo "    created stub user ${stub_email}"
            fi
            [ -n "${stub_uid}" ] || continue
            kc -f -o /dev/null -X PUT "${stub_admin}/users/${stub_uid}/reset-password" \
                -d "$(jq -nc --arg p "${stub_password}" '{type: "password", value: $p, temporary: false}')" ||
                echo "    WARN: could not set the password of stub user ${stub_email}" >&2
        done < <(jq -r '.stub.users[]? | "\(.email)\t\(.name)\t\(.password)"' <<<"${social_json}")
    fi

    if [ "${flow_ready}" = "yes" ]; then
    while IFS= read -r provider_alias; do
        [ -n "${provider_alias}" ] || continue
        entry="$(jq -c --arg a "${provider_alias}" '.providers[$a]' <<<"${social_json}")"
        provider_id="$(jq -r '.providerId' <<<"${entry}")"
        provider_label="$(jq -r '.label' <<<"${entry}")"
        provider_scope="$(jq -r '.scope // empty' <<<"${entry}")"
        provider_trusted="$(jq -r '.emailVerification == "trusted"' <<<"${entry}")"
        provider_config="$(jq -nc \
            --arg cid "$(jq -r '.clientId' <<<"${entry}")" \
            --arg cs "$(jq -r '.clientSecret' <<<"${entry}")" \
            --arg scope "${provider_scope}" '{
                clientId: $cid, clientSecret: $cs
            } + (if $scope == "" then {} else {defaultScope: $scope} end)')"
        if [ "${provider_id}" = "oidc" ]; then
            provider_config="$(jq -nc --argjson base "${provider_config}" \
                --arg ar "$(jq -r '.authorizeUrl' <<<"${entry}")" \
                --arg tr "$(jq -r '.tokenUrl' <<<"${entry}")" \
                --arg ui "$(jq -r '.userinfoUrl // empty' <<<"${entry}")" \
                --arg jw "$(jq -r '.jwksUrl // empty' <<<"${entry}")" \
                --arg iss "$(jq -r '.issuer // empty' <<<"${entry}")" \
                '$base + {authorizationUrl: $ar, tokenUrl: $tr}
                + (if $ui != "" then {userInfoUrl: $ui} else {} end)
                + (if $jw != "" then {
                    jwksUrl: $jw, validateSignature: "true", useJwksUrl: "true"
                } else {} end)
                + (if $iss != "" then {issuer: $iss} else {} end)')"
        elif [ "${provider_id}" = "openshift-v4" ]; then
            provider_base="$(jq -r '.baseUrl // empty' <<<"${entry}")"
            if [ -n "${provider_base}" ]; then
                provider_config="$(jq -c --arg b "${provider_base}" '. + {baseUrl: $b}' <<<"${provider_config}")"
            fi
        elif [ "${provider_id}" = "stackoverflow" ]; then
            # Keycloak's Stack Overflow provider needs the Stack Exchange key.
            provider_key="$(jq -r '.key // empty' <<<"${entry}")"
            if [ -n "${provider_key}" ]; then
                provider_config="$(jq -c --arg k "${provider_key}" '. + {key: $k}' <<<"${provider_config}")"
            fi
        fi
        idp_body="$(jq -nc \
            --arg alias "${provider_alias}" --arg pid "${provider_id}" \
            --arg label "${provider_label}" --arg flow "${social_flow}" \
            --argjson config "${provider_config}" --argjson trusted "${provider_trusted}" '{
                alias: $alias, providerId: $pid, displayName: $label, enabled: true,
                storeToken: false, trustEmail: $trusted, addReadTokenRoleOnCreate: false,
                firstBrokerLoginFlowAlias: $flow, config: $config
            }')"
        current="$(kc -w '\n%{http_code}' "${KADMIN}/identity-provider/instances/${provider_alias}")"
        current_code="$(printf '%s' "${current}" | tail -n1)"
        if [ "${current_code}" = "200" ]; then
            current_provider="$(printf '%s' "${current}" | sed '$d' |
                jq -r '.providerId // empty' 2>/dev/null || true)"
            if [ "${current_provider}" != "${provider_id}" ]; then
                kc -o /dev/null -X DELETE "${KADMIN}/identity-provider/instances/${provider_alias}" || true
                current_code="404"
            fi
        fi
        if [ "${current_code}" = "404" ]; then
            kc -f -o /dev/null -X POST "${KADMIN}/identity-provider/instances" -d "${idp_body}" ||
                echo "    WARN: could not create the ${provider_alias} identity provider" >&2
            echo "    created ${provider_alias}"
        elif [ "${current_code}" = "200" ]; then
            kc -f -o /dev/null -X PUT "${KADMIN}/identity-provider/instances/${provider_alias}" -d "${idp_body}" ||
                echo "    WARN: could not update the ${provider_alias} identity provider" >&2
        else
            echo "    WARN: could not read the ${provider_alias} identity provider (${current_code})" >&2
        fi
    done < <(jq -r '.providers | keys[]' <<<"${social_json}")

    # A provider no longer configured must not stay a usable door.
    while IFS= read -r provider_alias; do
        [ -n "${provider_alias}" ] || continue
        jq -e --arg a "${provider_alias}" '.providers | has($a)' <<<"${social_json}" >/dev/null 2>&1 &&
            continue
        if [ "$(kc -o /dev/null -w '%{http_code}' -X DELETE \
            "${KADMIN}/identity-provider/instances/${provider_alias}")" = "204" ]; then
            echo "    removed ${provider_alias}"
        fi
    done < <(jq -r '.aliases[]?' <<<"${social_json}")
    fi
fi

# The forge OAuth application this used to need is no longer a door.
old_app_id="$(api "${FORGEJO_URL}/api/v1/user/applications/oauth2" | jq -r '[.[]? | select(.name == "decap")][0].id // empty')"
if [ -n "${old_app_id}" ]; then
    api -o /dev/null -X DELETE "${FORGEJO_URL}/api/v1/user/applications/oauth2/${old_app_id}"
    echo "    removed the unused forge OAuth application"
fi

# --- 9. one site repository per user, seeded from the website template -------
echo "==> Sites"
work="$(mktemp -d)"
SEED_WORK="${work}"

# Writes a site template into a repository: the same content for a person's
# site and an organisation's, differing only in the repository it points at.
#
# seed_site <dir> <remote> <owner> <repo> <label> [template] [seed-marker] [shared-dirs]
#
# The template defaults to the shared one. A seed marker names a file whose
# presence means the site already carries its own content: the platform site is
# seeded that way, because from then on it is maintained in its repository.
# Shared dirs are copied verbatim — the design tokens the site builds against.
seed_site() {
    local dir="$1" remote="$2" owner="$3" repo_name="$4" label="$5"
    local tpl="${6:-${TEMPLATE_DIR}}" marker="${7:-}" shared="${8:-}"

    # A repository already carrying its content is not cloned at all: on a
    # one-minute schedule, paying for history the seed will not touch is what
    # makes a large cluster miss the job's deadline.
    if [ -n "${marker}" ] && [ "$(api -o /dev/null -w '%{http_code}' \
        "${FORGEJO_URL}/api/v1/repos/${owner}/${repo_name}/contents/${marker}")" = "200" ]; then
        echo "    keep    ${label} (maintained in its repository)"
        return 0
    fi

    if [ -d "${dir}/.git" ]; then
        git -C "${dir}" pull --quiet --ff-only origin main || true
    else
        git clone --quiet "${remote}" "${dir}" 2>/dev/null || {
            echo "    cannot clone ${label}; leaving the repository empty"
            return 0
        }
    fi

    if [ -n "${marker}" ] && [ -e "${dir}/${marker}" ]; then
        echo "    keep    ${label} (maintained in its repository)"
        return 0
    fi

    rm -rf "${dir:?}/src" "${dir:?}/public"
    cp -r "${tpl}/src" "${tpl}/public" "${dir}/"
    # The site's build runs its own scripts (token generation), so they travel too.
    [ -d "${tpl}/scripts" ] && cp -r "${tpl}/scripts" "${dir}/"
    cp "${tpl}/package.json" "${tpl}/astro.config.mjs" "${dir}/"
    [ -f "${tpl}/package-lock.json" ] && cp "${tpl}/package-lock.json" "${dir}/"

    # A shared dir is a build dependency: a missing one fails the seed
    # rather than shipping a repository that cannot build.
    for entry in ${shared}; do
        [ -e "${entry}" ] || fail "seeding ${label}: missing shared dir ${entry}"
        cp -r "${entry}" "${dir}/"
    done

    sed -i "s|repo: .*|repo: ${owner}/${repo_name}|" "${dir}/public/admin/config.yml"

    if git -C "${dir}" status --porcelain | grep -q .; then
        git -C "${dir}" add -A
        git -C "${dir}" -c user.name=seed -c user.email=seed@${TALOS_CLOUD_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local} \
            commit --quiet -m "chore: seed the site"
        git -C "${dir}" push --quiet origin main
        echo "    seeded  ${label}"
    else
        echo "    current ${label}"
    fi
}

while IFS=$'\t' read -r username slug; do
    api -o /dev/null -X POST "${FORGEJO_URL}/api/v1/admin/users/${username}/repos" \
        -d '{"name":"site","private":true,"auto_init":true,"default_branch":"main"}' || true

    repo="${work}/${username}"
    remote="https://seed-bootstrap:${TOKEN}@${FORGEJO_URL#https://}/${username}/site.git"
    # Seeded once, then left alone: the repository is where the owner edits, and a
    # recurring seed would overwrite that every minute. The marker is a file the
    # template writes, so an empty repository still gets its site. The design
    # system travels with it, so a user's site builds against the same tokens.
    seed_site "${repo}" "${remote}" "${username}" "site" "${username}/site" "" "astro.config.mjs" "src/design-system"
done <<<"${slugs}"

# --- 9a. the platform's own site --------------------------------------------
#
# `talos-cloud.local` is a site like the others: it lives in the platform
# organisation's `website` repository, and its administrators edit it through the
# CMS. Serving it from the deployment instead was the earlier layout, which left
# the content outside the platform's own tooling.
echo "==> Platform site"
PLATFORM_ORG="${PLATFORM_NAME:-talos-cloud}"
platform_owner="$(forge_login "${KEYCLOAK_REALM_ADMIN_USERNAME}")"
if [ "$(api -o /dev/null -w '%{http_code}' "${FORGEJO_URL}/api/v1/orgs/${PLATFORM_ORG}")" != "200" ]; then
    code="$(api -o /dev/null -w '%{http_code}' -X POST \
        "${FORGEJO_URL}/api/v1/admin/users/${platform_owner}/orgs" \
        -d "$(jq -nc --arg o "${PLATFORM_ORG}" '{username: $o, visibility: "private"}')")"
    case "${code}" in
        201|200) echo "    created org ${PLATFORM_ORG} (owner ${platform_owner})" ;;
        *) fail "creating the platform organisation returned ${code}" ;;
    esac
fi
code="$(api -o /dev/null -w '%{http_code}' -X POST \
    "${FORGEJO_URL}/api/v1/orgs/${PLATFORM_ORG}/repos" \
    -d '{"name":"website","private":true,"auto_init":true,"default_branch":"main"}')"
case "${code}" in
    201|200|409) ;;
    *) fail "creating ${PLATFORM_ORG}/website returned ${code}" ;;
esac
seed_site "${work}/org-${PLATFORM_ORG}" \
    "https://seed-bootstrap:${TOKEN}@${FORGEJO_URL#https://}/${PLATFORM_ORG}/website.git" \
    "${PLATFORM_ORG}" "website" "${PLATFORM_ORG}/website" \
    "${PLATFORM_DIR}" "src/content/site/index.md" "src/design-system"

# --- 9b. one site per organisation ------------------------------------------
#
# An organisation is a pair of realm groups, `<name>-admins` and `<name>-users`;
# the platform's own organisation is skipped, because `talos-cloud.local` is served by
# the deployment rather than by a repository. Each org gets a Forgejo
# organisation holding a `website` repository, its admins own that organisation,
# and the site is served at `<org>.talos-cloud.local`.
echo "==> Organisation sites"
org_slugs=""
if [ -n "${KADMIN_TOKEN:-}" ]; then
    org_names="$(declared_orgs)" ||
        fail "could not read the organisation groups from Keycloak; organisation sites left unchanged"

    while IFS= read -r org; do
        [ -n "${org}" ] || continue
        org_slug="$(slugify_name "${org}")"

        # The admins of the organisation, by username.
        admin_group_id="$(kc_all "${KADMIN}/groups" \
            | jq -r --arg n "${org}-admins" '[.[] | select(.name == $n)][0].id // empty')"
        org_admins="$(kc_all "${KADMIN}/groups/${admin_group_id}/members" \
            | jq -r '.[].username' 2>/dev/null || true)"
        first_admin="$(head -n1 <<<"${org_admins}")"
        first_admin_login="$(forge_login "${first_admin}")"

        if [ -z "${first_admin}" ]; then
            echo "    ${org}: no admins, skipped"
            continue
        fi

        # The Forgejo organisation is created under its first admin, so that
        # account owns it and can grant the rest. The forge knows that person by
        # the local part of their address, never the address itself.
        if [ "$(api -o /dev/null -w '%{http_code}' "${FORGEJO_URL}/api/v1/orgs/${org}")" != "200" ]; then
            code="$(api -o /dev/null -w '%{http_code}' -X POST \
                "${FORGEJO_URL}/api/v1/admin/users/${first_admin_login}/orgs" \
                -d "$(jq -nc --arg o "${org}" '{username: $o, visibility: "private"}')")"
            case "${code}" in
                201|200) echo "    created org ${org} (owner ${first_admin_login})" ;;
                *) fail "creating the Forgejo organisation ${org} returned ${code}" ;;
            esac
        fi

        # The rest of the admins join the Owners team, so they can manage it too.
        owners_team="$(api "${FORGEJO_URL}/api/v1/orgs/${org}/teams" \
            | jq -r '[.[] | select(.name == "Owners")][0].id // empty')"
        while IFS= read -r member; do
            member_login="$(forge_login "${member}")"
            [ -n "${member_login}" ] && [ "${member_login}" != "${first_admin_login}" ] || continue
            api -o /dev/null -X PUT \
                "${FORGEJO_URL}/api/v1/orgs/${org}/teams/${owners_team}/members/${member_login}" || true
        done <<<"${org_admins}"

        # The website repository, seeded from the same template as a user's.
        code="$(api -o /dev/null -w '%{http_code}' -X POST \
            "${FORGEJO_URL}/api/v1/orgs/${org}/repos" \
            -d '{"name":"website","private":true,"auto_init":true,"default_branch":"main"}')"
        case "${code}" in
            201) echo "    created ${org}/website" ;;
            409) ;;
            *) [ "${code}" = "200" ] || fail "creating ${org}/website returned ${code}" ;;
        esac

        # The site itself, seeded exactly as a user's repository is — the same
        # template, and the same design system it builds against.
        seed_site "${work}/org-${org}" \
            "https://seed-bootstrap:${TOKEN}@${FORGEJO_URL#https://}/${org}/website.git" \
            "${org}" "website" "${org}/website" "" "astro.config.mjs" "src/design-system"

        org_slugs="${org_slugs}${org}=${org_slug} "
    done <<<"${org_names}"
fi
[ -n "${org_slugs}" ] && echo "    hosts: $(printf '%s' "${org_slugs}" | tr ' ' '\n' | grep . | awk -F= -v d="${TALOS_CLOUD_DOMAIN}" '{printf "%s.%s ", $2, d}')" || echo "    none declared"


# --- 9c. what the portal may offer ------------------------------------------
#
# The portal decides nothing itself: it reads this list to answer "what address
# may this name take", and asks about nothing the realm has not told it.
if [ -n "${signup_dir}" ] && [ -d "${signup_dir}" ]; then
    jq -n --argjson users "${users_json}" --arg orgs "${org_slugs}" \
        '{emails: [$users[].username],
          orgs: ($orgs | split(" ") | map(select(. != "") | split("=")[1]))}' \
        > "${signup_dir}/directory.json.tmp" && mv "${signup_dir}/directory.json.tmp" "${signup_dir}/directory.json"
    echo "==> the portal may offer $(jq -r '.emails | length' "${signup_dir}/directory.json") address(es)"
fi

# --- 10. route every site host to the sites service -------------------------
#
# The host list is data rather than configuration, so these rules are generated
# here instead of living in the app's manifests: one rule per user, organisation
# and platform host.
{
    printf 'apiVersion: networking.k8s.io/v1\nkind: Ingress\nmetadata:\n  name: sites-users\n  namespace: %s\n' "${TALOS_CLOUD_NAMESPACE}"
    # Local pins websecure + mkcert; elsewhere the certResolver issues.
    if [ "${TALOS_CLOUD_ENV:-local}" = "local" ]; then
        printf '  annotations:\n    traefik.ingress.kubernetes.io/router.entrypoints: websecure\n    traefik.ingress.kubernetes.io/router.tls: "true"\n'
    fi
    printf 'spec:\n  ingressClassName: traefik\n  rules:\n'
    while IFS=$'\t' read -r user slug; do
        printf "    - host: %s.${TALOS_CLOUD_DOMAIN}\n      http:\n        paths:\n" "${slug}"
        printf '          - path: /\n            pathType: Prefix\n            backend:\n              service:\n                name: sites\n                port:\n                  number: 8080\n'
    done <<<"${slugs}"
    for platform_host in "${TALOS_CLOUD_DOMAIN}" "www.${TALOS_CLOUD_DOMAIN}"; do
        printf '    - host: %s\n      http:\n        paths:\n' "${platform_host}"
        printf '          - path: /\n            pathType: Prefix\n            backend:\n              service:\n                name: sites\n                port:\n                  number: 8080\n'
    done
    for pair in ${org_slugs}; do
        printf "    - host: %s.${TALOS_CLOUD_DOMAIN}\n      http:\n        paths:\n" "${pair#*=}"
        printf '          - path: /\n            pathType: Prefix\n            backend:\n              service:\n                name: sites\n                port:\n                  number: 8080\n'
    done
} | "${KUBECTL[@]}" apply -f - >/dev/null
echo "==> ingress rules for $(awk -v d="${TALOS_CLOUD_DOMAIN}" '{printf "%s.%s ", $2, d}' <<<"${slugs}")"

# --- 11. hand the sync token and the user list to the sites app --------------
# The seed also runs on a timer in-cluster, so it writes the secret and restarts
# the sites deployment only when what the app serves has changed: a restart on
# every run would keep the site down.
desired_users="$(awk '{printf "%s=%s ", $1, $2}' <<<"${slugs}")"

sync_current=true
secret_exists_in_cluster sites-sync || sync_current=false
[ "${desired_users}" = "$(secret_value sites-sync users)" ] || sync_current=false
[ "${org_slugs}" = "$(secret_value sites-sync orgs)" ] || sync_current=false
[ "${TOKEN}" = "$(secret_value sites-sync seed-token)" ] || sync_current=false
[ "${READ_TOKEN}" = "$(secret_value sites-sync token)" ] || sync_current=false
[ "${FORGE_TOKEN}" = "$(secret_value sites-sync forge-token)" ] || sync_current=false
[ "${TOKEN_SCHEME}" = "${token_store}" ] || sync_current=false

# The portal reads the signup client's secret at start-up too, so a rotation needs
# the same restart — and a rotated secret changes no account list.
signup_hash="$(secret_value signup-key key | sha256sum | cut -c1-16)"
running_signup_hash="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites \
    -o jsonpath='{.spec.template.metadata.annotations.talos-cloud-signup-hash}' 2>/dev/null || true)"
signup_current=true
[ "${signup_hash}" = "${running_signup_hash}" ] || signup_current=false

if ! ${sync_current}; then
    # Which input moved: a token that is minted afresh would restart the app on
    # every run, so the difference is named rather than guessed at.
    diff_key() { [ "$2" = "$(secret_value sites-sync "$3")" ] || echo "    differs: $1"; }
    diff_key users "${desired_users}" users
    diff_key orgs "${org_slugs}" orgs
    diff_key seed-token "${TOKEN}" seed-token
    diff_key build-token "${READ_TOKEN}" token
    diff_key forge-token "${FORGE_TOKEN}" forge-token
    [ "${TOKEN_SCHEME}" = "${token_store}" ] ||
        echo "    differs: token-scheme (stored '${token_store}')"
fi

if ${sync_current} && ${signup_current}; then
    echo "==> the sites app already serves every account"
else
    if ! ${sync_current}; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic sites-sync \
            --from-literal=token="${READ_TOKEN}" \
            --from-literal=forge-token="${FORGE_TOKEN}" \
            --from-literal=seed-token="${TOKEN}" \
            --from-literal=token-scheme="${TOKEN_SCHEME}" \
            --from-literal=username=seed-bootstrap \
            --from-literal=users="${desired_users}" \
            --from-literal=orgs="${org_slugs}" \
            --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
        echo "==> sites-sync secret updated"
    fi

    # The sites server reads both at start-up; a change to either only takes
    # effect after a restart. The annotation is what rolls the pod.
    # The signup key is the portal's alone; the controller only needs the tokens it
    # reads at boot, so its restart carries no annotation to remove again.
    if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites >/dev/null 2>&1; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment sites --type merge -p \
            "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-signup-hash\":\"${signup_hash}\"}}}}}" >/dev/null
    fi
    for workload in sites sites-sync; do
        restart_workload "$workload"
        echo "==> ${workload} restarted with the new accounts"
    done
fi

# --- 12. one S3 bucket and key per user -------------------------------------
#
# Every member owns one default bucket `<uuid>-default` and one seeded key
# scoped to it. The gateway prints a new key's secret only at creation, so it
# is kept in the Secret `s3-member-<slug>`: a key whose Secret is lost is
# repaired from the gateway's record, and a Secret naming no live key is
# refused rather than handed someone else's storage.
#
# Every bucket carries the quota policy's default. The storage service applies
# the same file when a member creates a bucket, so the two cannot disagree.
echo "==> S3 buckets and keys"

quotas_file="src/apps/s3-gateway/config/bucket-quotas.json"
if [ ! -f "${quotas_file}" ]; then
    fail "missing the bucket quota policy: ${quotas_file}"
fi
quota_bytes="$(jq -r '.default.maxSize' "${quotas_file}")"
quota_max_objects_json="$(jq -r '.default.maxObjects' "${quotas_file}")"
if ! [[ "${quota_bytes}" =~ ^[0-9]+$ ]] || [ "${quota_bytes}" -le 0 ]; then
    fail "the bucket quota policy has no positive default.maxSize"
fi

gateway_key_secret() { # <access-key-id>
    gateway_admin GetKeyInfo "$(jq -nc --arg id "$1" '{id: $id, showSecretKey: true}')" 2>/dev/null \
        | jq -r '.secretAccessKey // empty'
}

bucket_keys() { # <global-alias>
    local bucket="$1" info
    info="$(gateway_admin GetBucketInfo "$(jq -nc --arg bucket "${bucket}" '{globalAlias: $bucket}')" 2>/dev/null)" \
        || return 1
    jq -r '.keys[] | "\(.accessKeyId) \(.name)"' <<<"${info}" 2>/dev/null || return 1
}

storage_accounts="$(jq -r '.[] | "\(.username)\t\(.id)"' <<<"${users_json}" | while IFS=$'\t' read -r login namespace; do
    printf '%s\t%s\t%s\n' "${login}" "${namespace}" "$(slugify_name "${login%@*}")"
done)"

while IFS=$'\t' read -r user namespace slug; do
    [ -n "${slug}" ] || continue
    [ -n "${namespace}" ] || fail "the realm user ${user} has no Keycloak id"
    bucket="${namespace}-default"
    key="${namespace}-default"
    secret_name="s3-member-${slug}"

    # The account's key is the one its Secret names, and only while the gateway
    # still knows an id by that name: a Secret pointing anywhere else is not
    # evidence of ownership, and neither is a name on a grant.
    keys_json="$(gateway_list_keys)" || fail "could not list the storage keys"
    key_ids="$(jq -r '.[].accessKeyId' <<<"${keys_json}")"
    named_keys="$(jq -r --arg n "${key}" '[.[] | select(.name == $n)] | length' <<<"${keys_json}")"
    if [ "${named_keys}" -gt 1 ]; then
        fail "${key} exists ${named_keys} times in the gateway; resolve the duplicate by hand, then seed again"
    fi
    access_key_id=""
    stored_id="$(secret_value "${secret_name}" access-key-id)"
    if [ -n "${stored_id}" ] && grep -qx "${stored_id}" <<<"${key_ids}" \
        && [ "$(jq -r --arg id "${stored_id}" '.[] | select(.accessKeyId == $id) | .name' <<<"${keys_json}")" = "${key}" ]; then
        access_key_id="${stored_id}"
    fi

    bucket_exists=no
    if gateway_bucket_exists "${bucket}"; then bucket_exists=yes; fi
    if [ -z "${access_key_id}" ] && [ "${bucket_exists}" = yes ]; then
        fail "${bucket} exists but ${secret_name} names no key of this account; delete the bucket, or create ${key} and grant it, then seed again"
    fi
    # A key is never widened: the seeded key may only hold this account's
    # default bucket, never another account's or another bucket's grant.
    if [ -n "${access_key_id}" ]; then
        buckets_json="$(gateway_list_buckets)" || fail "could not list the storage buckets"
        if ! jq -ne --argjson keys "${keys_json}" --argjson buckets "${buckets_json}" \
            --arg id "${access_key_id}" --arg allowed "${bucket}" '
            ($buckets | map({key: .id, value: (.globalAliases[0])}) | from_entries) as $names
            | [ $keys[] | select(.accessKeyId == $id) | (.buckets // [])[].id ] as $granted
            | ($granted | map(. as $bid | ($names[$bid] // "") == $allowed) | all)
        '; then
            fail "${key} (${access_key_id}) has grants outside ${bucket}; refusing to widen its access"
        fi
    fi

    if [ -n "${access_key_id}" ]; then
        stored_secret="$(secret_value "${secret_name}" secret-access-key)"
        stored_bucket="$(secret_value "${secret_name}" bucket)"
        if [ -z "${stored_secret}" ] || [ "${stored_bucket}" != "${bucket}" ]; then
            if [ -z "${stored_secret}" ]; then
                stored_secret="$(gateway_key_secret "${access_key_id}")"
            fi
            if [ -z "${stored_secret}" ]; then
                fail "could not read the secret of ${access_key_id} to repair ${secret_name}"
            fi
            secret_access_key="${stored_secret}"
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic "${secret_name}" \
                --from-literal=access-key-id="${access_key_id}" \
                --from-literal=secret-access-key="${secret_access_key}" \
                --from-literal=bucket="${bucket}" \
                --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
            echo "    repair  ${secret_name}"
        else
            echo "    current ${key}"
        fi
    else
        clashing="$(jq -r --arg n "${key}" '[.[] | select(.name == $n) | .accessKeyId] | join(",")' <<<"${keys_json}")"
        if [ -n "${clashing}" ]; then
            fail "${key} already exists (${clashing}) but ${secret_name} does not name it; resolve that key by hand, then seed again"
        fi
        created="$(gateway_admin CreateKey "$(jq -nc --arg n "${key}" '{name: $n, neverExpires: true}')")" \
            || fail "could not create the S3 key for ${user}"
        access_key_id="$(jq -r '.accessKeyId // empty' <<<"${created}")"
        secret_access_key="$(jq -r '.secretAccessKey // empty' <<<"${created}")"
        if [ -z "${access_key_id}" ] || [ -z "${secret_access_key}" ]; then
            fail "could not create the S3 key for ${user}"
        fi
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic "${secret_name}" \
            --from-literal=access-key-id="${access_key_id}" \
            --from-literal=secret-access-key="${secret_access_key}" \
            --from-literal=bucket="${bucket}" \
            --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
        echo "    key     ${key}"
    fi

    if [ "${bucket_exists}" = no ]; then
        gateway_admin CreateBucket "$(jq -nc --arg n "${bucket}" '{globalAlias: $n}')" >/dev/null \
            || fail "could not create ${bucket}"
        echo "    bucket  ${bucket}"
    else
        granted="$(bucket_keys "${bucket}")" || fail "could not read the grants on ${bucket}"
        foreign="$(grep -v "^${access_key_id} " <<<"${granted}" | grep -v '^$' | paste -sd, - || true)"
        if [ -n "${foreign}" ]; then
            fail "${bucket} is granted to ${foreign}; refusing to give ${user} a bucket that is not theirs"
        fi
        if ! grep -q "^${access_key_id} " <<<"${granted}"; then
            fail "${bucket} exists but is not granted to ${access_key_id}; refusing to adopt it"
        fi
    fi

    bucket_id="$(gateway_admin GetBucketInfo "$(jq -nc --arg b "${bucket}" '{globalAlias: $b}')" \
        | jq -r '.id // empty')"
    if [ -z "${bucket_id}" ]; then
        fail "could not read ${bucket}'s id"
    fi
    gateway_admin AllowBucketKey "$(jq -nc --arg b "${bucket_id}" --arg k "${access_key_id}" \
        '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: true}}')" >/dev/null \
        || fail "could not grant ${access_key_id} access to ${bucket}"

    quota_json="$(jq -nc --argjson size "${quota_bytes}" --argjson objects "${quota_max_objects_json}" \
        '{maxSize: $size, maxObjects: $objects}')"
    gateway_admin UpdateBucket "$(jq -nc --arg id "${bucket_id}" --argjson q "${quota_json}" \
        '{id: $id, quotas: $q}')" >/dev/null \
        || fail "could not apply the quota policy to ${bucket}"
done <<<"${storage_accounts}"

# --- 13. the bearer the portal and the storage service share ------------------
#
# The portal is the only caller, so the token between them is one value both
# read once: a Secret is how they carry the same one, and it survives an apply.
echo "==> Storage service bearer"
storage_secret="sites-storage"
if secret_present_or_fail "${storage_secret}"; then
    storage_bearer="$(secret_value "${storage_secret}" token)"
    storage_import_bearer="$(secret_value "${storage_secret}" import-token)"
else
    storage_bearer=""
    storage_import_bearer=""
fi
previous_bearer="${storage_bearer}"
storage_bearer="${storage_bearer:-$(openssl rand -hex 32)}"
storage_import_bearer="${storage_import_bearer:-$(openssl rand -hex 32)}"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic "${storage_secret}" \
    --from-literal=token="${storage_bearer}" \
    --from-literal=import-token="${storage_import_bearer}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
if [ -z "${previous_bearer}" ]; then
    echo "    secret  ${storage_secret}"
else
    echo "    current ${storage_secret}"
fi

# The pods read both at boot rather than on every request, so a change to either
# rolls them: the annotation covers the bearer *and* the administration token, so
# a reissued token cannot leave a pod answering 401 with the old one.
# Read back rather than reused: after a reissue the Secret holds the new token,
# and hashing the old one would roll the pods again on the very next run.
storage_admin="$(secret_value "${gateway_secret}" admin-token)"
storage_hash="$(printf '%s' "${storage_bearer}${storage_import_bearer}${storage_admin}" | sha256sum | cut -c1-16)"
for workload in sites sites-storage sites-importer; do
    if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "${workload}" >/dev/null 2>&1; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment "${workload}" --type merge -p \
            "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-storage-hash\":\"${storage_hash}\"}}}}}" >/dev/null
    fi
done

echo "==> Inbuxa mailboxes"
inbuxa_mailboxes_ready=no
if inbuxa_available; then
    if ! inbuxa_reconcile_domain; then
        echo "WARN: Inbuxa DNS records could not be reconciled; will retry next run" >&2
    fi
    if ! inbuxa_ensure_accounts; then
        echo "WARN: Inbuxa mailboxes could not be reconciled; will retry next run" >&2
    else
        inbuxa_mailboxes_ready=yes
    fi
fi

# --- 14. Nextcloud accounts, their Garage-backed drive and the dev inbox -----
#
# Task 1 let user_oidc provision an account from the token at first sign-in. A
# mount, though, belongs to an existing account. The reconcile pass pre-creates
# each realm account through user_oidc's OCS API only while the account is
# missing, attaches an external-storage mount at the drive root using the seeded
# key, and seeds the skeleton into the bucket once each mount exists — recorded
# on the mount so a member's edit or deletion is never overwritten. Every step
# is idempotent; a failure is logged and retried by the next run.
echo "==> Nextcloud accounts and drive mounts"

# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh

# Validate the provisioning configs before applying them, so a stale master
# password can never overwrite accounts before the guard rejects it.
nextcloud_check_mail_provisioning() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php -r '
require "/var/www/html/lib/base.php";
$manager = \OCP\Server::get(\OCA\Mail\Service\Provisioning\Manager::class);
$configs = $manager->getConfigs();
$wildcards = 0;
foreach ($configs as $config) {
    if ($config->getMasterPasswordEnabled() === true) {
        fwrite(STDERR, "the mail provisioning still uses a master password\n");
        exit(1);
    }
    if ($config->getProvisioningDomain() === "*") {
        $wildcards++;
    }
}
if ($wildcards > 1) {
    fwrite(STDERR, "multiple wildcard mail provisioning configurations\n");
    exit(1);
}
if ($wildcards === 0) {
    fwrite(STDERR, "no wildcard mail provisioning configuration\n");
    exit(1);
}'
}

# Mirror of Mail's provisioning manager: returns each user's stored, decrypted
# password so the seeder can verify it against the Inbuxa credential's marker.
# stdin carries one Nextcloud uid per line; absent accounts answer null and an
# unreadable or mismatched credential pair answers "" so it is rotated.
nextcloud_read_mail_passwords() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php -r '
ini_set("display_errors", "stderr");
error_reporting(E_ALL & ~E_DEPRECATED);
require "/var/www/html/lib/base.php";
$prefix = \OC::$server->get(\OCP\IConfig::class)->getSystemValueString("dbtableprefix", "oc_");
$db = \OC::$server->get(\OCP\IDBConnection::class);
$crypto = \OC::$server->get(\OCP\Security\ICrypto::class);
$out = [];
while (($line = fgets(STDIN)) !== false) {
    $uid = rtrim($line, "\r\n");
    if ($uid === "") {
        continue;
    }
    $rows = $db->executeQuery(
        "SELECT inbound_password, outbound_password FROM {$prefix}mail_accounts WHERE user_id = ? AND provisioning_id IS NOT NULL",
        [$uid]
    )->fetchAll();
    if (count($rows) === 0) {
        $out[$uid] = null;
        continue;
    }
    $row = $rows[0];
    $stored = "";
    $inbound = (string)($row["inbound_password"] ?? "");
    $outbound = (string)($row["outbound_password"] ?? "");
    if ($inbound !== "" && $outbound !== "") {
        try {
            $decryptedIn = (string)$crypto->decrypt($inbound);
            $decryptedOut = (string)$crypto->decrypt($outbound);
            if ($decryptedIn !== "" && $decryptedIn === $decryptedOut) {
                $stored = $decryptedIn;
            }
        } catch (\Throwable $error) {
            $stored = "";
        }
    }
    $out[$uid] = $stored;
}
echo json_encode($out === [] ? new \stdClass() : $out);'
}

# Writes each provisioned Mail account's stored password through Mail's
# provisioning manager. stdin carries "<nextcloud uid>\t<password>" lines.
nextcloud_set_mail_passwords() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php -r '
ini_set("display_errors", "stderr");
error_reporting(E_ALL & ~E_DEPRECATED);
require "/var/www/html/lib/base.php";
$manager = \OCP\Server::get(\OCA\Mail\Service\Provisioning\Manager::class);
$configs = $manager->getConfigs();
$wildcards = 0;
foreach ($configs as $config) {
    if ($config->getMasterPasswordEnabled() === true) {
        fwrite(STDERR, "the mail provisioning still uses a master password\n");
        exit(1);
    }
    if ($config->getProvisioningDomain() === "*") {
        $wildcards++;
    }
}
if ($wildcards > 1) {
    fwrite(STDERR, "multiple wildcard mail provisioning configurations\n");
    exit(1);
}
if ($wildcards === 0) {
    fwrite(STDERR, "no wildcard mail provisioning configuration\n");
    exit(1);
}
$users = \OCP\Server::get(\OCP\IUserManager::class);
$missing = 0;
while (($line = fgets(STDIN)) !== false) {
    $line = rtrim($line, "\r\n");
    if ($line === "") {
        continue;
    }
    $parts = explode("\t", $line, 2);
    if (count($parts) !== 2 || $parts[0] === "" || $parts[1] === "") {
        continue;
    }
    $user = $users->get($parts[0]);
    if ($user === null) {
        fwrite(STDERR, "no Nextcloud user for " . $parts[0] . "\n");
        $missing++;
        continue;
    }
    // One member at a time: a global apply also
    // matches the break-glass admin, passwordless.
    if (!$manager->provisionSingleUser($configs, $user)) {
        fwrite(STDERR, "could not provision the Mail account for " . $parts[0] . "\n");
        $missing++;
        continue;
    }
    $manager->updatePassword($user, $parts[1], $configs);
}
if ($missing > 0) {
    exit(1);
}'
}

# Every realm login, paged: deprovisioning must see
# the members the provisioning projection hides.
realm_member_usernames() {
    local token first=0 page out='[]'
    token="$(kadmin_token)" || return 1
    [ -n "${token}" ] || return 1
    while :; do
        page="$(curl -sS -H "Authorization: Bearer ${token}" \
            "${AUTH_ORIGIN}/admin/realms/${REALM}/users?briefRepresentation=true&first=${first}&max=200" 2>/dev/null)" || return 1
        jq -e 'type == "array"' <<<"${page}" >/dev/null 2>&1 || return 1
        out="$(jq -c --argjson page "${page}" '. + $page' <<<"${out}")" || return 1
        if [ "$(jq 'length' <<<"${page}")" -lt 200 ]; then break; fi
        first=$((first + 200))
    done
    jq -r '.[]? | select(.username) | .username' <<<"${out}"
}

# Drops provisioned Mail accounts of non-members.
# Reads the member logins on stdin, one per line.
nextcloud_deprovision_non_members() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php -r '
ini_set("display_errors", "stderr");
error_reporting(E_ALL & ~E_DEPRECATED);
require "/var/www/html/lib/base.php";
$prefix = \OC::$server->get(\OCP\IConfig::class)->getSystemValueString("dbtableprefix", "oc_");
$db = \OC::$server->get(\OCP\IDBConnection::class);
$manager = \OCP\Server::get(\OCA\Mail\Service\Provisioning\Manager::class);
$members = [];
while (($line = fgets(STDIN)) !== false) {
    $uid = rtrim($line, "\r\n");
    if ($uid !== "") {
        $members[$uid] = true;
    }
}
if (count($members) === 0) {
    fwrite(STDERR, "no realm members; refusing to unprovision any Mail account\n");
    exit(1);
}
$dropped = [];
foreach ($db->executeQuery("SELECT DISTINCT user_id FROM {$prefix}mail_accounts WHERE provisioning_id IS NOT NULL")->fetchAll() as $row) {
    if (!isset($members[$row["user_id"]])) {
        $manager->unprovisionSingleUser($row["user_id"]);
        $dropped[] = $row["user_id"];
    }
}
// unprovisionSingleUser() returns void and swallows database errors: the
// account is only gone once a fresh read says so, or it would be reported
// dropped and never retried.
$stuck = [];
foreach ($db->executeQuery("SELECT DISTINCT user_id FROM {$prefix}mail_accounts WHERE provisioning_id IS NOT NULL")->fetchAll() as $row) {
    if (!isset($members[$row["user_id"]])) {
        $stuck[] = $row["user_id"];
    }
}
if (count($stuck) > 0) {
    fwrite(STDERR, "could not unprovision the non-member Mail account of " . implode(", ", $stuck) . "\n");
    exit(1);
}
foreach ($dropped as $uid) {
    echo "    dropped non-member Mail account " . $uid . "\n";
}'
}

# Inbuxa members authenticate with an app password stored encrypted in their
# provisioned Nextcloud Mail account. The credential description fingerprints
# the stored value, so a matching one converges and a missing or mismatched
# value rotates. Local smtp4dev takes any credential, so it gets a fixed
# development value rather than minting an Inbuxa credential that cannot exist.
nextcloud_reconcile_member_mail_passwords() {
    local updates cleanup created account_json account_id label stored current
    local create_out new_id new_secret keep stale_id login name aid id failed=no
    local nc_uids
    if ! nc_uids="$(nextcloud_occ user:list --output=json --limit=0 2>/dev/null |
        jq -r 'keys[]')"; then
        echo "WARN: could not read Nextcloud's users; mail passwords not reconciled" >&2
        return 1
    fi
    if smtp4dev_available; then
        if ! { while IFS=$'\t' read -r login _; do
            [ -n "${login}" ] || continue
            if ! grep -Fxq -- "${login}" <<<"${nc_uids}"; then
                echo "WARN: ${login} has no Nextcloud user; Mail password skipped" >&2
                continue
            fi
            printf '%s\t%s\n' "${login}" "smtp4dev"
        done < <(jq -r '.[]? | [.username // empty, .id // empty] | @tsv' <<<"${users_json:-[]}"); } |
            nextcloud_set_mail_passwords; then
            echo "WARN: Nextcloud could not store the local mail credentials" >&2
            return 1
        fi
        if ! realm_member_usernames | nextcloud_deprovision_non_members; then
            echo "WARN: Nextcloud could not drop a non-member mail account; will retry next run" >&2
            return 1
        fi
        return 0
    fi
    if ! inbuxa_available; then
        return 0
    fi
    if [ "${inbuxa_mailboxes_ready:-no}" != yes ]; then
        echo "WARN: Inbuxa mailboxes are not ready; member app passwords not reconciled" >&2
        return 1
    fi
    local stored_json
    if ! stored_json="$(jq -r '.[]? | .username // empty' <<<"${users_json:-[]}" |
        nextcloud_read_mail_passwords)"; then
        echo "WARN: could not read the Nextcloud Mail passwords" >&2
        return 1
    fi
    if ! jq -e 'type == "object"' <<<"${stored_json}" >/dev/null 2>&1; then
        echo "WARN: Nextcloud Mail did not answer a password map" >&2
        return 1
    fi
    local domain_id
    INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)" || return 1
    domain_id="$(inbuxa_domain_id)" || return 1
    [ -n "${domain_id}" ] || return 1
    label="${INBUXA_APP_PASSWORD_LABEL_MEMBER}"
    updates="$(mktemp)"
    cleanup="$(mktemp)"
    created="$(mktemp)"
    while IFS=$'\t' read -r login _; do
        [ -n "${login}" ] || continue
        if ! grep -Fxq -- "${login}" <<<"${nc_uids}"; then
            echo "WARN: ${login} has no Nextcloud user; Mail password skipped" >&2
            continue
        fi
        stored="$(jq -r --arg uid "${login}" '.[$uid] // ""' <<<"${stored_json}")"
        name="$(printf '%s' "${login%%@*}" | tr '[:upper:]' '[:lower:]')"
        if inbuxa_reserved_login "${name}"; then
            continue
        fi
        if ! account_json="$(inbuxa_account "${login}" "${domain_id}")"; then
            echo "WARN: could not read the Inbuxa account for ${login}" >&2
            failed=yes
            continue
        fi
        if [ -z "${account_json}" ]; then
            echo "WARN: Inbuxa has no account for ${login}; app password skipped" >&2
            failed=yes
            continue
        fi
        account_id="$(jq -r '.id // empty' <<<"${account_json}")"
        [ -n "${account_id}" ] || { failed=yes; continue; }
        if ! current="$(inbuxa_app_password_id "${account_json}" "${label}" "${stored}")"; then
            failed=yes
            continue
        fi
        if [ -z "${current}" ]; then
            if ! create_out="$(inbuxa_create_app_password "${account_id}" "${label}")"; then
                echo "WARN: could not create an app password for ${login}" >&2
                failed=yes
                continue
            fi
            new_id="${create_out%%$'\t'*}"
            new_secret="${create_out#*$'\t'}"
            printf '%s\t%s\n' "${login}" "${new_secret}" >> "${updates}"
            printf '%s\t%s\n' "${account_id}" "${new_id}" >> "${created}"
            keep="${new_id}"
        else
            keep="${current}"
            # Converged members still pass through provisioning.
            printf '%s\t%s\n' "${login}" "${stored}" >> "${updates}"
        fi
        while IFS= read -r stale_id; do
            [ -n "${stale_id}" ] || continue
            [ "${stale_id}" = "${keep}" ] && continue
            printf '%s\t%s\n' "${account_id}" "${stale_id}" >> "${cleanup}"
        done < <(inbuxa_app_password_ids "${account_json}" "${label}")
    done < <(jq -r '.[]? | [.username // empty, .id // empty] | @tsv' <<<"${users_json:-[]}")
    if [ -s "${updates}" ]; then
        if ! nextcloud_set_mail_passwords < "${updates}"; then
            echo "WARN: Nextcloud could not store the member mail app passwords; will retry next run" >&2
            while IFS=$'\t' read -r aid id; do
                [ -n "${aid}" ] || continue
                inbuxa_destroy_app_passwords "${aid}" "${id}" ||
                    echo "WARN: could not revoke an unused member app password (${id})" >&2
            done < "${created}"
            rm -f "${updates}" "${cleanup}" "${created}"
            return 1
        fi
    fi
    while IFS=$'\t' read -r aid id; do
        [ -n "${aid}" ] || continue
        if ! inbuxa_destroy_app_passwords "${aid}" "${id}"; then
            echo "WARN: could not remove a stale member app password (${id})" >&2
            failed=yes
        fi
    done < "${cleanup}"
    rm -f "${updates}" "${cleanup}" "${created}"
    [ "${failed}" = no ] || return 1
    if ! realm_member_usernames | nextcloud_deprovision_non_members; then
        echo "WARN: Nextcloud could not drop a non-member mail account; will retry next run" >&2
        return 1
    fi
}

# Calls user_oidc's OCS provisioning API as the break-glass admin. The admin
# user and password and the payload all travel on stdin (three sections: user
# line, password line, JSON), so nothing is on a command line or left on disk;
# the Host header is the trusted Service name.
nextcloud_provision_user() { # <payload>
    local php
    php='$raw = (string)stream_get_contents(STDIN);
$lines = explode("\n", $raw, 3);
if (count($lines) < 3) { fwrite(STDERR, "no auth\n"); exit(1); }
$in = json_decode($lines[2], true);
if (!is_array($in)) { fwrite(STDERR, "no payload\n"); exit(1); }
$params = http_build_query(array(
    "providerId" => (int)$in["providerId"],
    "userId" => $in["uid"],
    "displayName" => $in["displayName"],
    "email" => $in["email"],
    "quota" => $in["quota"],
));
$headers = "Authorization: Basic " . base64_encode($lines[0] . ":" . $lines[1]) . "\r\n"
    . "Host: nextcloud\r\n"
    . "OCS-APIRequest: true\r\n"
    . "Content-Type: application/x-www-form-urlencoded\r\n"
    . "Accept: application/json\r\n";
$ctx = stream_context_create(array("http" => array(
    "method" => "POST",
    "header" => $headers,
    "content" => $params,
    "ignore_errors" => true,
    "timeout" => 30,
)));
$body = @file_get_contents($in["url"], false, $ctx);
$status = 0;
if (isset($http_response_header[0]) && preg_match("~HTTP/[0-9.]+ ([0-9]+)~", $http_response_header[0], $m)) {
    $status = (int)$m[1];
}
$data = json_decode((string)$body, true);
if ($status !== 200 || !isset($data["ocs"]["meta"]["status"]) || $data["ocs"]["meta"]["status"] !== "ok") {
    fwrite(STDERR, "provision failed (" . $status . "): " . substr((string)$body, 0, 300) . PHP_EOL);
    exit(1);
}
echo $data["ocs"]["data"]["user_id"] ?? $in["uid"];'
    printf '%s\n%s\n%s' "${nc_admin_user}" "${nc_admin_pass}" "$1" |
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- php -r "$php"
}

# Copies any skeleton file missing from the mounted drive, refreshing the file
# cache from the bucket first so a pre-existing object is never overwritten. It
# runs inside the Nextcloud pod to read the baked skeleton and talk to the
# instance directly; the mount's marker decides whether it runs at all.
nextcloud_seed_skeleton() { # <uid>
    local uid="$1"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- bash -s -- "${uid}" <<'EOS'
set -euo pipefail
uid="$1"
occ=(php /var/www/html/occ)
"${occ[@]}" files:scan --path="/${uid}/files" >/dev/null
for source in /usr/share/talos-cloud/skeleton/*; do
    [ -f "${source}" ] || continue
    name="$(basename "${source}")"
    # Garage has no conditional writes (If-None-Match is ignored), so the
    # existence check right before the write is the closest guard available:
    # a file present at this moment is never replaced.
    existing="$("${occ[@]}" files:list --output=json "/${uid}/files")"
    if grep -Fq "\"name\":\"${name}\"" <<<"${existing}"; then
        continue
    fi
    "${occ[@]}" files:put "${source}" "/${uid}/files/${name}" >/dev/null
done
EOS
}

# Writes a mount config option from a value on stdin, so a member's key never
# appears on occ's argv or in the process list. The pod-side shell owns the
# temporary file and removes it on exit or signal, so the credential does not
# outlive the call; a stale file from a killed run is cleared by the reconciler.
nextcloud_set_mount_value() { # <mount-id> <config-key> <value>
    local id="$1" config_key="$2" value="$3"
    printf '%s' "${value}" | "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" \
        exec -i -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- bash -c '
set -euo pipefail
id="$1"
config_key="$2"
umask 077
tmp="$(mktemp "/tmp/talos-cloud-external-${id}-${config_key}.XXXXXX")"
trap '\''rm -f "${tmp}"'\'' EXIT INT TERM
cat > "${tmp}"
php /var/www/html/occ files_external:config "${id}" "${config_key}" "${tmp}" --value-from-file >/dev/null
' _ "${id}" "${config_key}"
}

# Clears mount-value temporary files a killed reconcile may have left in the
# pod, so no member credential stays readable on disk.
nextcloud_clear_mount_temps() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -c nextcloud deployment/nextcloud -- \
        runuser -u www-data -- sh -c 'rm -f /tmp/talos-cloud-external-*' >/dev/null 2>&1 || true
}

# Converges the member's external-storage mount at the drive root and proves it
# answers when it was created or changed. A second mount, or one shared with
# another user or a group, is refused rather than guessed at. NEXTCLOUD_MOUNTS is
# the one list read before the user loop; NEXTCLOUD_MOUNT_ID, _MOUNT_CHANGED and
# _SKELETON_PENDING tell the caller what it must still do for this member.
nextcloud_ensure_mount() { # <uid> <bucket> <access-key> <secret-key>
    local uid="$1" bucket="$2" access_key="$3" secret_key="$4"
    local selected count id config_drift config_key value verify_json verdict marker
    NEXTCLOUD_MOUNT_CHANGED=no
    NEXTCLOUD_MOUNT_ID=""
    NEXTCLOUD_SKELETON_PENDING=no
    # Only system (admin) mounts are the platform drive; a member's personal
    # mount is never adopted or rewritten. A mount with no applicable users is
    # global or group-scoped and also applies here; catching it prevents a second
    # mount being created beside it.
    selected="$(jq -c --arg uid "${uid}" '
        [ .[] | select(.type == "admin")
            | select(.mount_point == "/")
            | select(((.applicable_users // []) | length == 0)
                or ((.applicable_users // []) | index($uid))) ]
    ' <<<"${NEXTCLOUD_MOUNTS}")" || return 1
    count="$(jq 'length' <<<"${selected}")" || return 1
    if [ "${count}" -gt 1 ]; then
        echo "WARN: ${uid} has ${count} mounts at /; refusing to guess which is the drive" >&2
        return 1
    fi
    if [ "${count}" -eq 0 ]; then
        if ! id="$(nextcloud_occ files_external:create / amazons3 amazons3::accesskey \
            --config bucket="${bucket}" \
            --config hostname=s3-gateway \
            --config port=9000 \
            --config region=talos-cloud \
            --config use_ssl=false \
            --config use_path_style=true \
            --config legacy_auth=false \
            --applicable-user "${uid}" \
            --output=json 2>/dev/null | tr -d '[:space:]')"; then
            echo "WARN: could not create the Nextcloud drive mount for ${uid}" >&2
            return 1
        fi
        if ! [[ "${id}" =~ ^[0-9]+$ ]]; then
            echo "WARN: files_external:create answered '${id}' for ${uid}" >&2
            return 1
        fi
        nextcloud_set_mount_value "${id}" key "${access_key}" || return 1
        nextcloud_set_mount_value "${id}" secret "${secret_key}" || return 1
        nextcloud_occ files_external:option "${id}" enable_sharing true >/dev/null || return 1
        nextcloud_occ files_external:option "${id}" filesystem_check_changes 1 >/dev/null || return 1
        NEXTCLOUD_MOUNT_CHANGED=yes
        NEXTCLOUD_MOUNT_ID="${id}"
        NEXTCLOUD_SKELETON_PENDING=yes
    else
        selected="$(jq -c '.[0]' <<<"${selected}")" || return 1
        if [ "$(jq -r '.authentication_type // ""' <<<"${selected}")" != "amazons3::accesskey" ]; then
            echo "WARN: the mount at / for ${uid} is not the drive's S3 storage" >&2
            return 1
        fi
        if [ "$(jq -c '.applicable_users // []' <<<"${selected}")" != "$(jq -cn --arg uid "${uid}" '[$uid]')" ] ||
            [ "$(jq -c '.applicable_groups // []' <<<"${selected}")" != "[]" ]; then
            echo "WARN: the drive mount for ${uid} is shared with another user or group" >&2
            return 1
        fi
        id="$(jq -r '.mount_id' <<<"${selected}")" || return 1
        NEXTCLOUD_MOUNT_ID="${id}"
        marker="$(jq -r '((.options.talos_cloud_skeleton_seeded // "") | tostring)' <<<"${selected}")"
        if [ "${marker}" != "1" ]; then NEXTCLOUD_SKELETON_PENDING=yes; fi
        config_drift="$(jq -r --arg bucket "${bucket}" '
            [
              (if (.configuration.bucket // "") != $bucket then "bucket" else empty end),
              (if (.configuration.hostname // "") != "s3-gateway" then "hostname" else empty end),
              (if ((.configuration.port // "") | tostring) != "9000" then "port" else empty end),
              (if (.configuration.region // "") != "talos-cloud" then "region" else empty end),
              (if ((.configuration.use_ssl // false) | tostring) != "false" then "use_ssl" else empty end),
              (if ((.configuration.use_path_style // false) | tostring) != "true" then "use_path_style" else empty end),
              (if ((.configuration.legacy_auth // false) | tostring) != "false" then "legacy_auth" else empty end)
            ] | .[]
        ' <<<"${selected}")" || return 1
        # The credentials are compared in the shell so they never reach jq's
        # command line.
        if [ "$(jq -r '.configuration.key // ""' <<<"${selected}")" != "${access_key}" ]; then
            config_drift="${config_drift:+${config_drift}$'\n'}key"
        fi
        if [ "$(jq -r '.configuration.secret // ""' <<<"${selected}")" != "${secret_key}" ]; then
            config_drift="${config_drift:+${config_drift}$'\n'}secret"
        fi
        while IFS= read -r config_key; do
            [ -n "${config_key}" ] || continue
            case "${config_key}" in
                bucket) value="${bucket}" ;;
                hostname) value="s3-gateway" ;;
                port) value="9000" ;;
                region) value="talos-cloud" ;;
                use_ssl) value="false" ;;
                use_path_style) value="true" ;;
                legacy_auth) value="false" ;;
                key) value="${access_key}" ;;
                secret) value="${secret_key}" ;;
                *) echo "WARN: unexpected mount option ${config_key}" >&2; return 1 ;;
            esac
            if [ "${config_key}" = "key" ] || [ "${config_key}" = "secret" ]; then
                nextcloud_set_mount_value "${id}" "${config_key}" "${value}" || return 1
            else
                nextcloud_occ files_external:config "${id}" "${config_key}" "${value}" >/dev/null || return 1
            fi
            NEXTCLOUD_MOUNT_CHANGED=yes
        done <<<"${config_drift}"
        if [ "$(jq -r '((.options.enable_sharing // false) | tostring)' <<<"${selected}")" != "true" ]; then
            nextcloud_occ files_external:option "${id}" enable_sharing true >/dev/null || return 1
            NEXTCLOUD_MOUNT_CHANGED=yes
        fi
        if [ "$(jq -r '((.options.filesystem_check_changes // 0) | tostring)' <<<"${selected}")" != "1" ]; then
            nextcloud_occ files_external:option "${id}" filesystem_check_changes 1 >/dev/null || return 1
            NEXTCLOUD_MOUNT_CHANGED=yes
        fi
    fi
    if [ "${NEXTCLOUD_MOUNT_CHANGED}" = yes ]; then
        verify_json="$(nextcloud_occ files_external:verify "${id}" --output=json 2>/dev/null)" || {
            echo "WARN: could not verify the Nextcloud drive mount for ${uid}" >&2
            return 1
        }
        verdict="$(jq -r 'if type == "array" then .[0] else . end | "\(.status // "") \(.code // -1)"' <<<"${verify_json}" 2>/dev/null || true)"
        if [ "${verdict}" != "ok 0" ]; then
            echo "WARN: the Nextcloud drive mount for ${uid} is not reachable: ${verify_json}" >&2
            return 1
        fi
    fi
}

if ! "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud >/dev/null 2>&1; then
    echo "    nextcloud is not deployed; skipping accounts"
else
    nc_admin_user="$(secret_value nextcloud-credentials nextcloud-username)"
    nc_admin_pass="$(secret_value nextcloud-credentials nextcloud-password)"
    nc_provider_id=""
    if [ -n "${nc_admin_user}" ] && [ -n "${nc_admin_pass}" ]; then
        nc_provider_id="$(nextcloud_occ user_oidc:providers --output=json 2>/dev/null \
            | jq -r '
                if type == "array" then
                    map(select(.identifier == "talos-cloud")) | .[0].id // empty
                elif .identifier == "talos-cloud" then
                    .id // empty
                else empty
                end
            ' 2>/dev/null || true)"
    fi
    if [ -z "${nc_admin_user}" ] || [ -z "${nc_admin_pass}" ]; then
        echo "WARN: Nextcloud credentials are missing; will retry next run" >&2
    elif ! [[ "${nc_provider_id}" =~ ^[0-9]+$ ]]; then
        echo "WARN: the Nextcloud user_oidc provider 'talos-cloud' is not configured; will retry next run" >&2
    elif ! NEXTCLOUD_USERS="$(nextcloud_occ user:list --output=json --limit=0 2>/dev/null)" ||
        ! jq -e 'type == "object"' <<<"${NEXTCLOUD_USERS}" >/dev/null 2>&1; then
        echo "WARN: could not read Nextcloud's user list; will retry next run" >&2
    elif ! NEXTCLOUD_MOUNTS="$(nextcloud_occ files_external:list --output=json --show-password --all 2>/dev/null)" ||
        ! jq -e 'type == "array"' <<<"${NEXTCLOUD_MOUNTS}" >/dev/null 2>&1; then
        echo "WARN: could not read Nextcloud's external mounts; will retry next run" >&2
    else
        nextcloud_clear_mount_temps
        while IFS=$'\t' read -r nc_user nc_email nc_display namespace; do
            [ -n "${nc_user}" ] || continue
            [ -n "${nc_display}" ] || nc_display="${nc_user}"
            slug="$(slugify_name "${nc_user%@*}")"
            bucket="${namespace}-default"
            access_key="$(secret_value "s3-member-${slug}" access-key-id)"
            secret_key="$(secret_value "s3-member-${slug}" secret-access-key)"
            stored_bucket="$(secret_value "s3-member-${slug}" bucket)"
            if [ -z "${access_key}" ] || [ -z "${secret_key}" ] || [ "${stored_bucket}" != "${bucket}" ]; then
                echo "WARN: s3-member-${slug} is missing or does not name ${bucket}; Nextcloud drive not reconciled for ${nc_user}" >&2
                continue
            fi
            account_exists=yes
            if ! jq -e --arg uid "${nc_user}" 'has($uid)' <<<"${NEXTCLOUD_USERS}" >/dev/null 2>&1; then
                account_exists=no
            fi
            # Provisioning copies the skeleton over whatever exists, so it runs
            # only while the account is missing; existing accounts are never
            # re-provisioned and a member's edits are left alone. The account
            # list is a snapshot, so recheck right before the call: a member who
            # signed in since must not have their first session overwritten.
            if [ "${account_exists}" = no ] &&
                nextcloud_occ user:info "${nc_user}" >/dev/null 2>&1; then
                account_exists=yes
            fi
            if [ "${account_exists}" = no ]; then
                payload="$(jq -nc \
                    --arg url "http://localhost/ocs/v2.php/apps/user_oidc/api/v1/user?format=json" \
                    --argjson providerId "${nc_provider_id}" \
                    --arg uid "${nc_user}" \
                    --arg displayName "${nc_display}" \
                    --arg email "${nc_email}" \
                    --arg quota "${quota_bytes}" \
                    '{url:$url, providerId:$providerId,
                      uid:$uid, displayName:$displayName, email:$email, quota:$quota}')"
                if ! nextcloud_provision_user "${payload}" >/dev/null; then
                    echo "WARN: Nextcloud could not provision ${nc_user}; will retry next run" >&2
                    continue
                fi
            fi
            if ! nextcloud_ensure_mount "${nc_user}" "${bucket}" "${access_key}" "${secret_key}"; then
                echo "WARN: Nextcloud could not mount the drive for ${nc_user}; will retry next run" >&2
                continue
            fi
            if [ "${NEXTCLOUD_SKELETON_PENDING}" = yes ]; then
                if ! nextcloud_seed_skeleton "${nc_user}"; then
                    echo "WARN: Nextcloud could not seed the skeleton for ${nc_user}; will retry next run" >&2
                    continue
                fi
                if ! nextcloud_occ files_external:option "${NEXTCLOUD_MOUNT_ID}" talos_cloud_skeleton_seeded 1 >/dev/null; then
                    echo "WARN: Nextcloud could not mark the skeleton seeded for ${nc_user}; will retry next run" >&2
                    continue
                fi
            fi
            echo "    drive   ${nc_user} -> ${bucket}"
        done < <(jq -r '.[] | [.username, (.email // ""), ([.firstName, .lastName] | map(select(. != null and . != "")) | join(" ")), .id] | @tsv' <<<"${users_json}")
        if smtp4dev_available || inbuxa_available; then
            # Members are provisioned one at a time;
            # a global apply also matches the admin.
            if ! nextcloud_check_mail_provisioning; then
                echo "WARN: Nextcloud mail provisioning is invalid; will retry next run" >&2
            elif ! nextcloud_reconcile_member_mail_passwords; then
                echo "WARN: Nextcloud member mail passwords could not be reconciled; will retry next run" >&2
            fi
        fi
    fi
fi

if ! inbuxa_reconcile_sender; then
    echo "WARN: the platform mail sender could not be reconciled; will retry next run" >&2
fi

if ! sites_resume_sync; then
    fail "could not resume sites-sync after account removal"
fi

if [ "${deletion_lock_held:-no}" = yes ]; then
    release_deletion_lock
fi

# --- 15. the member's data exports -----------------------------------------
# The portal queues a request for each member who asks; the seeder builds the
# archive from every service the account owns. The pass can run past the admin
# token's lifetime, so it is minted again here.
if declare -F kc >/dev/null 2>&1; then
    KADMIN_TOKEN="$(kadmin_token)"
    [ -n "${KADMIN_TOKEN}" ] ||
        fail "could not renew the identity provider token for the exports"
fi
# shellcheck source=src/scripts/export-accounts.sh
. src/scripts/export-accounts.sh
process_account_exports

echo "==> Done"
