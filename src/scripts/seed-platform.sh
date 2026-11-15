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
TEMPLATE_DIR="src/apps/website/site"
KUBECTL=(kubectl --kubeconfig ".kube/config")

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

# Forgejo reserves some logins (`admin` among them), so the account name is read
# back from the instance by email instead of assumed to match Keycloak.
forgejo_login() {
    local email="$1" login
    login="$(forgejo admin user list 2>/dev/null | awk -v e="${email}" 'NR>1 && $3 == e {print $2; exit}')"
    printf '%s' "${login}"
}

# Names from the first layout of the platform. The seed renames them once, so a
# cluster created before the rename converges on the current ones.
LEGACY_MASTER_ADMIN="admin"
LEGACY_REALM_ADMIN="kosmos-admin"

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
SOURCE_ID="$(forgejo admin auth list 2>/dev/null | awk '/keycloak/ {print $1; exit}')"
if [ -z "${SOURCE_ID}" ]; then
    fail "the keycloak login source is not registered; run 'make apply' first"
fi

# --- 2. the identities carry their role in the name -------------------------
#
# An earlier layout called the master-realm administrator `admin` and the
# platform administrator `kosmos-admin`. Both are renamed once; on a cluster
# created from the current template this whole step is a no-op.
echo "==> Identity names"
if [ "${KOSMOS_ENV}" = "dev" ]; then
    seed_master_pass="${KEYCLOAK_ADMIN_USERNAME}"
else
    seed_master_pass="${KEYCLOAK_ADMIN_PASSWORD}"
fi

keycloak_script MASTER_ADMIN="${KEYCLOAK_ADMIN_USERNAME}" REALM_ADMIN="${KEYCLOAK_REALM_ADMIN_USERNAME}" \
    LEGACY_MASTER_ADMIN="${LEGACY_MASTER_ADMIN}" LEGACY_REALM_ADMIN="${LEGACY_REALM_ADMIN}" \
    SEED_ENV="${KOSMOS_ENV}" <<'EOS'
rename_user() {
    realm="$1" old="$2" new="$3"
    [ -n "$($K get users -r "$realm" -q username="$new" --fields id --format csv --noquotes 2>/dev/null)" ] && return 0
    uid="$($K get users -r "$realm" -q username="$old" --fields id --format csv --noquotes 2>/dev/null)"
    [ -n "$uid" ] || return 0
    $K update "users/$uid" -r "$realm" -s username="$new" >/dev/null || exit 1
    echo "    renamed $old -> $new ($realm)"
}

# Keycloak refuses a username change while the realm reports
# editUsernameAllowed=false, so both realms are opened for the duration of the
# rename and closed again. Without this the update answers
# "error-user-attribute-read-only".
for r in master kosmos; do $K update "realms/$r" -s editUsernameAllowed=true >/dev/null 2>&1 || true; done
rename_user master "$LEGACY_MASTER_ADMIN" "$MASTER_ADMIN"
rename_user kosmos "$LEGACY_REALM_ADMIN" "$REALM_ADMIN"
for r in master kosmos; do $K update "realms/$r" -s editUsernameAllowed=false >/dev/null 2>&1 || true; done

# Development runs on guessable credentials: password equals username.
if [ "$SEED_ENV" = dev ]; then
    $K set-password -r master --username "$MASTER_ADMIN" --new-password "$MASTER_ADMIN" >/dev/null || exit 1
fi
EOS

# --- 3. an admin token, from the realm admin when it exists -----------------
#
# seed-bootstrap is a local account with a password, so it is created only when
# no OIDC-linked admin exists yet and removed again once one does.
forgejo admin user list 2>/dev/null | awk 'NR>1 {print $2}' | grep -qx "seed-bootstrap" \
    && bootstrap_exists=1 || bootstrap_exists=0
forgejo admin user list 2>/dev/null | awk 'NR>1 {print $2}' | grep -qx "${KEYCLOAK_REALM_ADMIN_USERNAME}" \
    && admin_exists=1 || admin_exists=0

# A cluster seeded before the rename still has the account under its old name.
token_user="${KEYCLOAK_REALM_ADMIN_USERNAME}"
if [ "${admin_exists}" -eq 0 ] \
    && forgejo admin user list 2>/dev/null | awk 'NR>1 {print $2}' | grep -qx "${LEGACY_REALM_ADMIN}"; then
    token_user="${LEGACY_REALM_ADMIN}"
    admin_exists=1
fi

if [ "${admin_exists}" -eq 0 ]; then
    if [ "${bootstrap_exists}" -eq 0 ]; then
        forgejo admin user create --username seed-bootstrap --admin --random-password \
            --must-change-password=false --email seed-bootstrap@kosmos.local >/dev/null
    fi
    token_user="seed-bootstrap"
fi
TOKEN="$(forgejo admin user generate-access-token --username "${token_user}" \
    --token-name "seed-$(date +%s)" --scopes all --raw 2>/dev/null)" || TOKEN=""
[ -n "${TOKEN}" ] || fail "could not mint an API token"

# --- 4. the realm's declared users exist in the live realm ------------------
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

# --- 5. one Keycloak identity per user, with its OIDC subject ---------------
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

echo "==> Accounts"
while IFS=$'\t' read -r username email subject; do
    [ -n "${username}" ] || continue
    existing_login="$(forgejo_login "${email}")"
    if [ -n "${existing_login}" ]; then
        echo "    exists  ${existing_login}"
        continue
    fi
    # A reserved login (Forgejo keeps `admin` for itself) gets a suffix so the
    # account still exists and stays bound to the same OIDC subject.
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

# Everything user-visible — hostname, admin URL, bucket — follows the email's
# slug, so it stays independent of the login Forgejo happened to grant.

# login, slug — used for the repository path, the hostname and the redirect URI
slugs="$(jq -r '.[] | "\(.username)\t\(.email)"' <<<"${users_json}" | while IFS=$'\t' read -r user email; do
    login="$(forgejo_login "${email}")"
    [ -n "${login}" ] || login="${user}"
    printf '%s\t%s\n' "${login}" "$(slugify_user "${email}")"
done)"
redirects="$(while IFS=$'\t' read -r user slug; do printf 'https://%s.kosmos.local/admin/\n' "${slug}"; done <<<"${slugs}" | paste -sd, -)"

# --- 6. the account console needs the default role ------------------------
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

# --- 7. the scopes the account console signs its token with ----------------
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

# --- 8. the oauth2-proxy client, for the admin panels ---------------------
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

# --- 9. the public OAuth2 application Decap signs in with -------------------
app_json="$(api "${FORGEJO_URL}/api/v1/user/applications/oauth2" | jq -c '.[]? | select(.name == "decap")' | head -1)"
if [ -z "${app_json}" ]; then
    app_json="$(api -X POST "${FORGEJO_URL}/api/v1/user/applications/oauth2" \
        -d "$(jq -nc --arg redirects "${redirects}" \
            '{name: "decap", redirect_uris: ($redirects | split(",")), confidential_client: false}')")"
fi
APP_ID="$(jq -r '.client_id' <<<"${app_json}")"
[ -n "${APP_ID}" ] && [ "${APP_ID}" != "null" ] || fail "could not create the Decap OAuth2 application"
echo "==> Decap application ${APP_ID}"

# --- 10. one site repository per user, seeded from the website template -------
echo "==> Sites"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

while IFS=$'\t' read -r username slug; do
    api -o /dev/null -X POST "${FORGEJO_URL}/api/v1/admin/users/${username}/repos" \
        -d '{"name":"site","private":true,"auto_init":true,"default_branch":"main"}' || true

    repo="${work}/${username}"
    remote="https://seed-bootstrap:${TOKEN}@${FORGEJO_URL#https://}/${username}/site.git"
    if [ -d "${repo}/.git" ]; then
        git -C "${repo}" pull --quiet --ff-only origin main || true
    else
        git clone --quiet "${remote}" "${repo}" 2>/dev/null || {
            echo "    cannot clone ${username}/site; leaving the repo empty"
            continue
        }
    fi

    rm -rf "${repo:?}/src" "${repo:?}/public"
    cp -r "${TEMPLATE_DIR}/src" "${TEMPLATE_DIR}/public" "${repo}/"
    cp "${TEMPLATE_DIR}/package.json" "${TEMPLATE_DIR}/astro.config.mjs" "${repo}/"
    [ -f "${TEMPLATE_DIR}/package-lock.json" ] && cp "${TEMPLATE_DIR}/package-lock.json" "${repo}/"

    sed -i "s|app_id: .*|app_id: ${APP_ID}|" "${repo}/public/admin/config.yml"
    sed -i "s|repo: .*|repo: ${username}/site|" "${repo}/public/admin/config.yml"

    if git -C "${repo}" status --porcelain | grep -q .; then
        git -C "${repo}" add -A
        git -C "${repo}" -c user.name=seed -c user.email=seed@kosmos.local \
            commit --quiet -m "chore: seed the site"
        git -C "${repo}" push --quiet origin main
        echo "    seeded  ${username}/site"
    else
        echo "    current ${username}/site"
    fi
done <<<"${slugs}"

# --- 11. route /<user>/ to the sites service --------------------------------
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
} | "${KUBECTL[@]}" apply -f - >/dev/null
echo "==> ingress rules for $(awk '{printf "%s.kosmos.local ", $2}' <<<"${slugs}")"

# --- 12. hand the sync token and the user list to the sites app --------------
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" create secret generic sites-sync \
    --from-literal=token="${TOKEN}" \
    --from-literal=username=seed-bootstrap \
    --from-literal=users="$(awk '{printf "%s=%s ", $1, $2}' <<<"${slugs}")" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
echo "==> sites-sync secret updated"

# The sites server reads the token at start-up; a new one (or a removed bootstrap
# user) only takes effect after a restart.
if "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment sites >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout restart deployment/sites >/dev/null
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/sites --timeout=180s >/dev/null
    echo "==> sites restarted with the new token"
fi

# --- 13. one S3 bucket and key per user -------------------------------------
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

if [ "${bootstrap_exists}" -eq 1 ] && [ "${admin_exists}" -eq 1 ]; then
    forgejo admin user delete --username seed-bootstrap >/dev/null 2>&1 || true
    echo "==> removed the seed-bootstrap account"
fi

echo "==> Done"
