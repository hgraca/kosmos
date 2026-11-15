#!/usr/bin/env bash
# Seeds a development platform so it is usable straight after `make apply`:
#
#   - one Forgejo account per Keycloak user, bound to the OIDC login source
#   - one `<user>/site` repository per user, seeded from the website template
#   - one public OAuth2 application for Decap CMS
#
# Idempotent: re-running it converges on the same state.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
FORGEJO_URL="${FORGEJO_URL:-https://git.kosmos.local}"
TEMPLATE_DIR="src/apps/sites/template"
KUBECTL=(kubectl --kubeconfig ".kube/config")

KOSMOS_ENV="${KOSMOS_ENV:-dev}"
OPS_USER="kosmos-ops"
# kcadm logs in with the bootstrap credentials; in development the password is
# the username, so the fallback covers a Secret that has not caught up yet.
if [ "${KOSMOS_ENV}" = "dev" ]; then
    seed_master_pass="${KEYCLOAK_ADMIN_USERNAME}"
else
    seed_master_pass="${KEYCLOAK_ADMIN_PASSWORD}"
fi

fail() {
    echo "SEED FAILED: $1" >&2
    exit 1
}

forgejo() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/forgejo -- forgejo -w /data "$@"
}

secret_exists_in_cluster() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get secret "$1" >/dev/null 2>&1
}

api() {
    curl -sS -H "Authorization: token ${TOKEN}" -H 'Content-Type: application/json' "$@"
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
    } | "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/keycloak -- \
        env SEED_MASTER_USER="${KEYCLOAK_ADMIN_USERNAME}" \
        SEED_MASTER_PASS="${seed_master_pass:-${KEYCLOAK_ADMIN_PASSWORD}}" \
        "$@" bash -s
}

echo "==> Seeding the platform"

# --- 1. the OIDC source must exist before accounts can be bound to it ---------
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/forgejo --timeout=300s >/dev/null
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
if grep -qx "${KEYCLOAK_REALM_ADMIN_USERNAME}" <<<"${admin_users}"; then
    token_user="${KEYCLOAK_REALM_ADMIN_USERNAME}"
elif [ -n "${admin_users}" ]; then
    token_user="$(head -n1 <<<"${admin_users}")"
else
    forgejo admin user create --username "${OPS_USER}" --admin --random-password \
        --must-change-password=false --email "${OPS_USER}@kosmos.local" >/dev/null 2>&1 || true
    token_user="${OPS_USER}"
    created_bootstrap=1
fi
TOKEN="$(forgejo admin user generate-access-token --username "${token_user}" \
    --token-name "seed-$(date +%s)" --scopes all --raw 2>/dev/null)" || TOKEN=""
[ -n "${TOKEN}" ] || fail "could not mint an API token"

# --- 3. the realm's declared users exist in the live realm ------------------
#
# The realm JSON is only imported when the realm is created, so a user added to
# the template never reaches a realm that already exists. Reconciling here keeps
# the template the single place a user is declared.
echo "==> Reconciling realm users"
declared_users="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get configmap keycloak-realm \
    -o jsonpath='{.data.kosmos-realm\.json}' 2>/dev/null \
    | jq -c '.users[] | {username, email, password: .credentials[0].value,
                          groups: [(.groups // [])[] | sub("^/"; "")]}' 2>/dev/null)"
[ -n "${declared_users}" ] || fail "could not read the declared users from the keycloak-realm configmap"

while IFS= read -r declared; do
    [ -n "${declared}" ] || continue
    d_user="$(jq -r '.username' <<<"${declared}")"
    d_email="$(jq -r '.email' <<<"${declared}")"
    d_pass="$(jq -r '.password' <<<"${declared}")"
    d_groups="$(jq -r '.groups | join(" ")' <<<"${declared}")"
    [ -n "${d_user}" ] && [ "${d_user}" != "null" ] || continue

    raw="$(keycloak_script SEED_USER="${d_user}" SEED_EMAIL="${d_email}" \
        SEED_PASS="${d_pass}" SEED_GROUPS="${d_groups}" SEED_ENV="${KOSMOS_ENV}" <<'EOS'
uid="$($K get users -r kosmos -q username="$SEED_USER" --fields id --format csv --noquotes 2>/dev/null)"
if [ -z "$uid" ]; then
    $K create users -r kosmos -s username="$SEED_USER" -s email="$SEED_EMAIL" \
        -s enabled=true -s emailVerified=true \
        -s firstName=Kosmos -s lastName=User >/dev/null || exit 1
    $K set-password -r kosmos --username "$SEED_USER" --new-password "$SEED_PASS" >/dev/null || exit 1
    echo created
else
    # Development keeps the password equal to the username, so a changed .env
    # cannot leave a stale password behind.
    if [ "$SEED_ENV" = dev ]; then
        $K set-password -r kosmos --username "$SEED_USER" --new-password "$SEED_USER" >/dev/null || exit 1
    fi
    echo exists
fi

# Membership goes through the user/groups sub-resource: a groups field on the
# user itself is read-only and silently ignored.
uid="$($K get users -r kosmos -q username="$SEED_USER" --fields id --format csv --noquotes)"
for g in $SEED_GROUPS; do
    gid=""
    while IFS=, read -r cand cname; do
        [ "$cname" = "$g" ] && { gid="$cand"; break; }
    done < <($K get groups -r kosmos -q search="$g" --fields id,name --format csv --noquotes 2>/dev/null)
    [ -n "$gid" ] || { echo "missing group $g" >&2; exit 1; }
    $K update "users/$uid/groups/$gid" -r kosmos -n >/dev/null 2>&1 || true
done
EOS
)" || fail "could not reconcile the realm user ${d_user}"

    result="$(printf '%s\n' "${raw}" | grep -E '^(created|exists)$' | tail -n1)"
    case "${result}" in
        created) echo "    created ${d_user}" ;;
        exists) echo "    exists  ${d_user}" ;;
        *) fail "unexpected result reconciling ${d_user}: ${raw}" ;;
    esac
done <<<"${declared_users}"

# --- 4. one Keycloak identity per user, with its OIDC subject ---------------
#
# Forgejo matches an external login on (provider, external id); the external id is
# the OIDC subject, which is the Keycloak user id. Creating the account with that
# id means the first login links instead of asking to link an existing account.
users_json="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/keycloak -- bash -c '
    export HOME=/tmp
    /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1
    /opt/keycloak/bin/kcadm.sh get users -r kosmos --fields id,username,email --format json 2>/dev/null
' | tail -n +1)"

if ! jq -e '. | type == "array"' <<<"${users_json}" >/dev/null 2>&1; then
    fail "could not read the realm's users"
fi

# my.username@kosmos.local -> my-username: the local part, lowercased and
# reduced to letters, digits and dashes.
slugify_user() {
    local local_part="${1%@*}"
    printf '%s' "${local_part}" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9]\+/-/g' -e 's/^-//' -e 's/-$//'
}

# An organisation's hostname comes from its realm group name.
slugify_name() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9]\+/-/g' -e 's/^-//' -e 's/-$//'
}

# Organisations declared in the realm: a `<name>-admins` group defines one. The
# platform's own organisation is left out — kosmos.local is served by the
# deployment, not by a repository.
declared_orgs() {
    [ -n "${KADMIN_TOKEN:-}" ] || return 0
    kc "${KADMIN}/groups?briefRepresentation=true&max=200" \
        | jq -r '.[].name' 2>/dev/null | grep -- '-admins$' \
        | sed 's/-admins$//' | grep -vx 'kosmos' || true
}

echo "==> Accounts"
while IFS=$'\t' read -r username email subject; do
    [ -n "${username}" ] || continue
    payload="$(jq -nc --argjson source "${SOURCE_ID}" --arg login "${subject}" \
        --arg user "${username}" --arg email "${email}" \
        '{source_id: $source, login_name: $login, username: $user, email: $email,
          must_change_password: false, send_notify: false}')"
    code="$(api -o /dev/null -w '%{http_code}' -X POST "${FORGEJO_URL}/api/v1/admin/users" -d "${payload}")"
    case "${code}" in
        201) echo "    created ${username}" ;;
        422) echo "    exists  ${username}" ;;
        *) fail "creating ${username} returned ${code}" ;;
    esac
done < <(jq -r '.[] | "\(.username)\t\(.email)\t\(.id)"' <<<"${users_json}")

# slug per user, used for the hostname, the admin URL and the redirect URI
slugs="$(jq -r '.[] | "\(.username)\t\(.email)"' <<<"${users_json}" | while IFS=$'\t' read -r user email; do
    printf '%s\t%s\n' "${user}" "$(slugify_user "${email}")"
done)"
redirects="$(while IFS=$'\t' read -r user slug; do printf 'https://%s.kosmos.local/admin/\n' "${slug}"; done <<<"${slugs}" | paste -sd, -)"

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
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/keycloak -- bash -c "
    export HOME=/tmp
    K=/opt/keycloak/bin/kcadm.sh
    \$K config credentials --server http://localhost:8080 --realm master \
        --user \"\$KC_BOOTSTRAP_ADMIN_USERNAME\" --password \"\$KC_BOOTSTRAP_ADMIN_PASSWORD\" >/dev/null 2>&1
    \$K add-roles -r kosmos --rname default-roles-kosmos --cclientid account \
        --rolename view-profile --rolename manage-account --rolename view-applications \
        --rolename view-consent --rolename manage-consent --rolename manage-account-links \
        --rolename view-groups --rolename delete-account >/dev/null 2>&1 || true
    for u in ${usernames}; do
        \$K add-roles -r kosmos --uusername \"\$u\" --rolename default-roles-kosmos >/dev/null 2>&1 || true
    done
" || true
echo "==> default role wired for ${usernames}"

# --- 6. the scopes the account console signs its token with ----------------
#
# `roles` too: without it the access token carries no role claims, and the
# console's profile call answers 403 even though the user holds the roles. The
# two account clients keep whatever scopes existed at import time, which is why
# they have to be attached explicitly here.
KADMIN_TOKEN="$(curl -sS -X POST "https://auth.kosmos.local/realms/master/protocol/openid-connect/token" \
    -d client_id=admin-cli -d "username=${KEYCLOAK_ADMIN_USERNAME}" \
    -d "password=${KEYCLOAK_ADMIN_PASSWORD}" -d grant_type=password 2>/dev/null | jq -r '.access_token // empty')"
if [ -n "${KADMIN_TOKEN}" ]; then
    kc() { curl -sS -H "Authorization: Bearer ${KADMIN_TOKEN}" -H 'Content-Type: application/json' "$@"; }
    KADMIN="https://auth.kosmos.local/admin/realms/kosmos"

    if [ -z "$(kc "${KADMIN}/client-scopes" | jq -r '.[] | select(.name=="roles") | .id')" ]; then
        kc -X POST "${KADMIN}/client-scopes" -o /dev/null -d '{"name":"roles","protocol":"openid-connect","attributes":{"include.in.token.scope":"true","display.on.consent.screen":"false"}}'
        rid="$(kc "${KADMIN}/client-scopes" | jq -r '.[] | select(.name=="roles") | .id')"
        kc -X POST "${KADMIN}/client-scopes/${rid}/protocol-mappers/models" -o /dev/null -d '{"name":"realm roles","protocol":"openid-connect","protocolMapper":"oidc-usermodel-realm-role-mapper","config":{"claim.name":"realm_access.roles","jsonType.label":"String","multivalued":"true","id.token.claim":"false","access.token.claim":"true","userinfo.token.claim":"false"}}'
        kc -X POST "${KADMIN}/client-scopes/${rid}/protocol-mappers/models" -o /dev/null -d '{"name":"client roles","protocol":"openid-connect","protocolMapper":"oidc-usermodel-client-role-mapper","config":{"claim.name":"resource_access.${client_id}.roles","jsonType.label":"String","multivalued":"true","id.token.claim":"false","access.token.claim":"true","userinfo.token.claim":"false"}}'
        echo "    created the roles client scope"
    fi

    for client in account account-console; do
        cid="$(kc "${KADMIN}/clients?clientId=${client}" | jq -r '.[0].id // empty')"
        [ -n "${cid}" ] || continue
        for scope in roles profile email; do
            sid="$(kc "${KADMIN}/client-scopes" | jq -r --arg n "${scope}" '.[] | select(.name==$n) | .id')"
            if [ -n "${sid}" ]; then
                kc -X PUT "${KADMIN}/clients/${cid}/default-client-scopes/${sid}" -o /dev/null
            fi
        done
    done
    echo "==> account console scopes attached"
else
    echo "WARN: could not reach the Keycloak admin API; account console scopes not reconciled" >&2
fi

# --- 7. the oauth2-proxy client, for the admin panels ---------------------
#
# Confidential, one redirect URI per protected host. The realm template carries
# it too; this reconciles a realm that was imported before it existed.
if [ -n "${OAUTH2_PROXY_CLIENT_SECRET:-}" ] && [ -n "${KADMIN_TOKEN:-}" ]; then
    panel_body="$(jq -nc --arg secret "${OAUTH2_PROXY_CLIENT_SECRET}" '{
        clientId: "oauth2-proxy", name: "Admin panels", enabled: true,
        protocol: "openid-connect", publicClient: false, secret: $secret,
        standardFlowEnabled: true, directAccessGrantsEnabled: false,
        redirectUris: ["https://garage.kosmos.local/oauth2/callback",
                       "https://traefik.kosmos.local/oauth2/callback"],
        webOrigins: ["https://garage.kosmos.local", "https://traefik.kosmos.local"],
        defaultClientScopes: ["profile", "email", "groups", "roles"],
        protocolMappers: [{
            name: "audience", protocol: "openid-connect",
            protocolMapper: "oidc-audience-mapper",
            config: {"included.custom.audience": "oauth2-proxy",
                     "id.token.claim": "true", "access.token.claim": "true"}
        }]
    }')"
    panel_id="$(kc "${KADMIN}/clients?clientId=oauth2-proxy" | jq -r '.[0].id // empty')"
    if [ -z "${panel_id}" ]; then
        kc -X POST "${KADMIN}/clients" -o /dev/null -d "${panel_body}"
        echo "    created the oauth2-proxy client"
    else
        kc -X PUT "${KADMIN}/clients/${panel_id}" -o /dev/null -d "${panel_body}"
        echo "    oauth2-proxy client current"
    fi
fi

# --- 8. the CMS application, and the token the site server exchanges --------
#
# The CMS talks to the forge directly, but it must not ask for consent on every
# login: Forgejo shows that page for a public client, and reuses a grant only for
# a confidential one. So the application is confidential, its secret stays in
# the cluster, and `sites` performs the code exchange — the browser never holds
# the secret and only receives the resulting token.
echo "==> CMS application"
cms_callbacks="$({
    while IFS=$'\t' read -r user slug; do
        printf 'https://%s.kosmos.local/admin/auth/callback\n' "${slug}"
    done <<<"${slugs}"
    while IFS= read -r org; do
        [ -n "${org}" ] && printf 'https://%s.kosmos.local/admin/auth/callback\n' "$(slugify_name "${org}")"
    done < <(declared_orgs)
    # The platform's own site: the same application, addressed without a slug.
    printf 'https://kosmos.local/admin/auth/callback\n'
    printf 'https://www.kosmos.local/admin/auth/callback\n' 
} | paste -sd, -)"

stored_secret="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get secret decap-oauth \
    -o jsonpath='{.data.client-secret}' 2>/dev/null | base64 -d 2>/dev/null || true)"
app_json="$(api "${FORGEJO_URL}/api/v1/user/applications/oauth2" | jq -c '.[]? | select(.name == "decap")' | head -1)"

# Updating an application through the API is a trap: omitting the confidential
# flag makes it public again (and the consent page returns), and omitting the
# secret regenerates it (and every exchange starts failing). So an application
# that is not exactly right is replaced, and the only reliable way to tell
# whether its secret still matches is to ask the token endpoint.
recreate=0
[ -n "${app_json}" ] || recreate=1
if [ "${recreate}" -eq 0 ]; then
    [ "$(jq -r '.confidential_client' <<<"${app_json}")" = "true" ] || recreate=1
    [ "$(jq -r '.redirect_uris | join(",")' <<<"${app_json}")" = "${cms_callbacks}" ] || recreate=1
fi
if [ "${recreate}" -eq 0 ] && [ -n "${stored_secret}" ]; then
    probe="$(curl -sS -X POST "${FORGEJO_URL}/login/oauth/access_token" \
        -d "client_id=$(jq -r '.client_id' <<<"${app_json}")" \
        -d "client_secret=${stored_secret}" -d grant_type=authorization_code \
        -d code=probe -d "redirect_uri=${cms_callbacks%%,*}" 2>/dev/null || true)"
    if grep -q 'invalid client secret' <<<"${probe}"; then
        echo "    the stored secret no longer matches; replacing the application"
        recreate=1
    fi
fi

if [ "${recreate}" -eq 1 ]; then
    [ -n "${app_json}" ] && api -o /dev/null -X DELETE \
        "${FORGEJO_URL}/api/v1/user/applications/oauth2/$(jq -r '.id' <<<"${app_json}")"
    app_json="$(api -X POST "${FORGEJO_URL}/api/v1/user/applications/oauth2" \
        -d "$(jq -nc --arg redirects "${cms_callbacks}" \
            '{name: "decap", redirect_uris: ($redirects | split(",")), confidential_client: true}')")"
    echo "    registered the CMS application"
fi

APP_ID="$(jq -r '.client_id' <<<"${app_json}")"
app_row_id="$(jq -r '.id' <<<"${app_json}")"
APP_SECRET="$(jq -r '.client_secret // empty' <<<"${app_json}")"
# The forge returns the secret only when the application is created.
[ -n "${APP_SECRET}" ] || APP_SECRET="${stored_secret}"
[ -n "${APP_ID}" ] && [ "${APP_ID}" != "null" ] || fail "could not register the CMS OAuth2 application"
[ -n "${APP_SECRET}" ] || fail "the CMS application has no secret and none is stored"

# A stable cookie secret, so a re-seed does not sign every session out.
cookie_secret="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get secret decap-oauth \
    -o jsonpath='{.data.cookie-secret}' 2>/dev/null | base64 -d 2>/dev/null || true)"
[ -n "${cookie_secret}" ] || cookie_secret="$(openssl rand -base64 32 | tr -d '\n')"

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" create secret generic decap-oauth \
    --from-literal=client-id="${APP_ID}" \
    --from-literal=client-secret="${APP_SECRET}" \
    --from-literal=cookie-secret="${cookie_secret}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
echo "==> Decap application ${APP_ID} (confidential)"

# Forgejo reuses a grant only for a confidential client, and only when a grant
# row exists; the first visit would otherwise still ask. The platform's own CMS
# is not a third-party application, so the consent is recorded here instead of
# interrupting the user. A failure leaves the consent page in place, which is
# correct behaviour, so it does not fail the seed.
if [ -n "${app_row_id}" ] && [ "${app_row_id}" != "null" ] && [ -n "${FORGEJO_POSTGRESQL_PASSWORD:-}" ]; then
    users_sql="$(while IFS=$'\t' read -r u slug; do printf "'%s'," "${u}"; done <<<"${slugs}" | sed 's/,$//')"
    if "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec postgresql-0 -- \
        env PGPASSWORD="${FORGEJO_POSTGRESQL_PASSWORD}" \
        psql -U "${FORGEJO_POSTGRESQL_USERNAME}" -d "${FORGEJO_POSTGRESQL_DATABASE}" -q -c "
            INSERT INTO oauth2_grant (user_id, application_id, counter, created_unix, updated_unix)
            SELECT u.id, ${app_row_id}, 1,
                   EXTRACT(EPOCH FROM now())::bigint, EXTRACT(EPOCH FROM now())::bigint
            FROM \"user\" u
            WHERE u.lower_name IN (${users_sql})
              AND NOT EXISTS (SELECT 1 FROM oauth2_grant g
                              WHERE g.user_id = u.id AND g.application_id = ${app_row_id});
        " >/dev/null 2>&1; then
        echo "    consent recorded for ${users_sql}"
    else
        echo "    could not record the consent; the CMS will ask once"
    fi
fi

# The organisation list is filled in later; the logout hosts below need it.
org_slugs=""

# --- 8b. let the provider return a signed-out browser to its site ----------
#
# Signing out of the CMS ends this platform's session and then visits the
# provider's logout. Keycloak only redirects back where the client declares, and
# the forge client mirrors its own redirect URIs by default, so every site host
# is listed here — that is what makes the logout silent instead of a page asking
# whether to log out.
if [ -n "${KADMIN_TOKEN:-}" ]; then
    logout_hosts="$( {
        printf 'https://kosmos.local/\nhttps://www.kosmos.local/\n'
        while IFS=$'\t' read -r user slug; do
            printf 'https://%s.kosmos.local/\n' "${slug}"
        done <<<"${slugs}"
        for pair in ${org_slugs}; do
            printf 'https://%s.kosmos.local/\n' "${pair#*=}"
        done
    } | sort -u | paste -sd'#' - | sed 's/#/##/g')"

    forgejo_client_id="$(kc "${KADMIN}/clients?clientId=forgejo" | jq -r '.[0].id // empty')"
    if [ -n "${forgejo_client_id}" ]; then
        current_uris="$(kc "${KADMIN}/clients/${forgejo_client_id}" | jq -r '.attributes["post.logout.redirect.uris"] // ""')"
        if [ "${current_uris}" != "${logout_hosts}" ]; then
            kc -o /dev/null -X PUT "${KADMIN}/clients/${forgejo_client_id}" \
                -d "$(kc "${KADMIN}/clients/${forgejo_client_id}" \
                    | jq -c --arg u "${logout_hosts}" '.attributes["post.logout.redirect.uris"] = $u')"
            echo "==> logout returns to $(tr '#' '\n' <<<"${logout_hosts}" | grep -c . ) site hosts"
        fi
    fi
fi

# --- 9. one site repository per user, seeded from the website template -------
echo "==> Sites"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# Writes the site template into a repository: the same content for a person's
# site and an organisation's, differing only in the repository it points at.
seed_site() {
    local dir="$1" remote="$2" owner="$3" repo_name="$4" label="$5"
    if [ -d "${dir}/.git" ]; then
        git -C "${dir}" pull --quiet --ff-only origin main || true
    else
        git clone --quiet "${remote}" "${dir}" 2>/dev/null || {
            echo "    cannot clone ${label}; leaving the repository empty"
            return 0
        }
    fi

    rm -rf "${dir:?}/src" "${dir:?}/public"
    cp -r "${TEMPLATE_DIR}/src" "${TEMPLATE_DIR}/public" "${dir}/"
    cp "${TEMPLATE_DIR}/package.json" "${TEMPLATE_DIR}/astro.config.mjs" "${dir}/"
    [ -f "${TEMPLATE_DIR}/package-lock.json" ] && cp "${TEMPLATE_DIR}/package-lock.json" "${dir}/"

    sed -i "s|app_id: .*|app_id: ${APP_ID}|" "${dir}/public/admin/config.yml"
    sed -i "s|repo: .*|repo: ${owner}/${repo_name}|" "${dir}/public/admin/config.yml"

    if git -C "${dir}" status --porcelain | grep -q .; then
        git -C "${dir}" add -A
        git -C "${dir}" -c user.name=seed -c user.email=seed@kosmos.local \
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
    seed_site "${repo}" "${remote}" "${username}" "site" "${username}/site"
done <<<"${slugs}"

# --- 9a. the platform's own site --------------------------------------------
#
# `kosmos.local` is a site like the others: it lives in the platform
# organisation's `website` repository, and its administrators edit it through the
# CMS. Serving it from the deployment instead was the earlier layout, which left
# the content outside the platform's own tooling.
echo "==> Platform site"
PLATFORM_ORG="kosmos"
platform_owner="${KEYCLOAK_REALM_ADMIN_USERNAME}"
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
    "${PLATFORM_ORG}" "website" "${PLATFORM_ORG}/website"

# --- 9b. one site per organisation ------------------------------------------
#
# An organisation is a pair of realm groups, `<name>-admins` and `<name>-users`;
# the platform's own organisation is skipped, because `kosmos.local` is served by
# the deployment rather than by a repository. Each org gets a Forgejo
# organisation holding a `website` repository, its admins own that organisation,
# and the site is served at `<org>.kosmos.local`.
echo "==> Organisation sites"
org_slugs=""
if [ -n "${KADMIN_TOKEN:-}" ]; then
    org_names="$(declared_orgs)"

    while IFS= read -r org; do
        [ -n "${org}" ] || continue
        org_slug="$(slugify_name "${org}")"

        # The admins of the organisation, by username.
        admin_group_id="$(kc "${KADMIN}/groups?briefRepresentation=true&max=200" \
            | jq -r --arg n "${org}-admins" '.[] | select(.name == $n) | .id' | head -1)"
        org_admins="$(kc "${KADMIN}/groups/${admin_group_id}/members?briefRepresentation=true" \
            | jq -r '.[].username' 2>/dev/null || true)"
        first_admin="$(head -n1 <<<"${org_admins}")"

        if [ -z "${first_admin}" ]; then
            echo "    ${org}: no admins, skipped"
            continue
        fi

        # The Forgejo organisation is created under its first admin, so that
        # account owns it and can grant the rest.
        if [ "$(api -o /dev/null -w '%{http_code}' "${FORGEJO_URL}/api/v1/orgs/${org}")" != "200" ]; then
            code="$(api -o /dev/null -w '%{http_code}' -X POST \
                "${FORGEJO_URL}/api/v1/admin/users/${first_admin}/orgs" \
                -d "$(jq -nc --arg o "${org}" '{username: $o, visibility: "private"}')")"
            case "${code}" in
                201|200) echo "    created org ${org} (owner ${first_admin})" ;;
                *) fail "creating the Forgejo organisation ${org} returned ${code}" ;;
            esac
        fi

        # The rest of the admins join the Owners team, so they can manage it too.
        owners_team="$(api "${FORGEJO_URL}/api/v1/orgs/${org}/teams" \
            | jq -r '.[] | select(.name == "Owners") | .id' | head -1)"
        while IFS= read -r member; do
            [ -n "${member}" ] && [ "${member}" != "${first_admin}" ] || continue
            api -o /dev/null -X PUT \
                "${FORGEJO_URL}/api/v1/orgs/${org}/teams/${owners_team}/members/${member}" || true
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

        # The site itself, seeded exactly as a user's repository is.
        seed_site "${work}/org-${org}" \
            "https://seed-bootstrap:${TOKEN}@${FORGEJO_URL#https://}/${org}/website.git" \
            "${org}" "website" "${org}/website"

        org_slugs="${org_slugs}${org}=${org_slug} "
    done <<<"${org_names}"
fi
[ -n "${org_slugs}" ] && echo "    hosts: $(printf '%s' "${org_slugs}" | tr ' ' '\n' | grep . | awk -F= '{printf "%s.kosmos.local ", $2}')" || echo "    none declared"

# --- 10. route /<user>/ to the sites service --------------------------------
#
# The user list is data rather than configuration, so these rules are generated
# here instead of living in the app's manifests. A longer prefix wins in Traefik,
# which keeps kosmos.local/ itself on the website.
{
    printf 'apiVersion: networking.k8s.io/v1\nkind: Ingress\nmetadata:\n  name: sites-users\n  namespace: %s\n' "${KOSMOS_NAMESPACE}"
    printf '  annotations:\n    traefik.ingress.kubernetes.io/router.entrypoints: websecure\n    traefik.ingress.kubernetes.io/router.tls: "true"\n'
    printf 'spec:\n  ingressClassName: traefik\n  rules:\n'
    while IFS=$'\t' read -r user slug; do
        printf '    - host: %s.kosmos.local\n      http:\n        paths:\n' "${slug}"
        printf '          - path: /\n            pathType: Prefix\n            backend:\n              service:\n                name: sites\n                port:\n                  number: 8080\n'
    done <<<"${slugs}"
    for platform_host in kosmos.local www.kosmos.local; do
        printf '    - host: %s\n      http:\n        paths:\n' "${platform_host}"
        printf '          - path: /\n            pathType: Prefix\n            backend:\n              service:\n                name: sites\n                port:\n                  number: 8080\n'
    done
    for pair in ${org_slugs}; do
        printf '    - host: %s.kosmos.local\n      http:\n        paths:\n' "${pair#*=}"
        printf '          - path: /\n            pathType: Prefix\n            backend:\n              service:\n                name: sites\n                port:\n                  number: 8080\n'
    done
} | "${KUBECTL[@]}" apply -f - >/dev/null
echo "==> ingress rules for $(awk '{printf "%s.kosmos.local ", $2}' <<<"${slugs}")"

# --- 11. hand the sync token and the user list to the sites app --------------
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" create secret generic sites-sync \
    --from-literal=token="${TOKEN}" \
    --from-literal=username=seed-bootstrap \
    --from-literal=users="$(awk '{printf "%s=%s ", $1, $2}' <<<"${slugs}")" \
    --from-literal=orgs="${org_slugs}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
echo "==> sites-sync secret updated"

# The sites server reads the token at start-up; a new one (or a removed bootstrap
# user) only takes effect after a restart.
if "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment sites >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout restart deployment/sites >/dev/null
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/sites --timeout=180s >/dev/null
    echo "==> sites restarted with the new token"
fi

# --- 12. one S3 bucket and key per user -------------------------------------
#
# The console is a platform-operator tool and sees every bucket. A user reaches
# storage through an S3 key scoped to a bucket of their own, so the seed creates
# both and keeps the key in a Secret: Garage prints a new key's secret once, so
# it cannot be recovered later and a lost one is replaced.
echo "==> S3 buckets and keys"
garage() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/garage -- /garage "$@"
}

while IFS=$'\t' read -r user slug; do
    [ -n "${slug}" ] || continue
    bucket="user-${slug}"
    key="user-${slug}"
    secret_name="garage-s3-${slug}"

    if ! garage bucket info "${bucket}" >/dev/null 2>&1; then
        garage bucket create "${bucket}" >/dev/null 2>&1
        echo "    bucket  ${bucket}"
    fi

    if garage key list 2>/dev/null | awk 'NR>1 {print $3}' | grep -qx "${key}" \
        && secret_exists_in_cluster "${secret_name}"; then
        echo "    current ${key}"
    else
        garage key list 2>/dev/null | awk 'NR>1 {print $3}' | grep -qx "${key}" \
            && garage key delete --yes "${key}" >/dev/null 2>&1
        created="$(garage key create "${key}" 2>/dev/null)"
        access_key_id="$(awk -F': *' '/^Key ID:/ {print $2}' <<<"${created}")"
        secret_access_key="$(awk -F': *' '/^Secret key:/ {print $2}' <<<"${created}")"
        if [ -z "${access_key_id}" ] || [ -z "${secret_access_key}" ]; then
            fail "could not create the S3 key for ${user}"
        fi
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" create secret generic "${secret_name}" \
            --from-literal=access-key-id="${access_key_id}" \
            --from-literal=secret-access-key="${secret_access_key}" \
            --from-literal=bucket="${bucket}" \
            --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
        echo "    key     ${key}"
    fi

    garage bucket allow --read --write "${bucket}" --key "${key}" >/dev/null 2>&1 \
        || fail "could not grant ${key} access to ${bucket}"
done <<<"${slugs}"

echo "==> Done"
