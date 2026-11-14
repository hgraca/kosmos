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

api() {
    curl -sS -H "Authorization: token ${TOKEN}" -H 'Content-Type: application/json' "$@"
}

echo "==> Seeding the platform"

# --- 1. the OIDC source must exist before accounts can be bound to it ---------
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/forgejo --timeout=300s >/dev/null
SOURCE_ID="$(forgejo admin auth list 2>/dev/null | awk '/keycloak/ {print $1; exit}')"
if [ -z "${SOURCE_ID}" ]; then
    fail "the keycloak login source is not registered; run 'make apply' first"
fi

# --- 2. a bootstrap admin, only used to call the admin API -------------------
if forgejo admin user list 2>/dev/null | awk 'NR>1 {print $2}' | grep -qx seed-bootstrap; then
    :
else
    forgejo admin user create --username seed-bootstrap --admin --random-password \
        --must-change-password=false --email seed-bootstrap@kosmos.local >/dev/null
fi
TOKEN="$(forgejo admin user generate-access-token --username seed-bootstrap \
    --token-name "seed-$(date +%s)" --scopes all --raw 2>/dev/null)" || TOKEN=""
[ -n "${TOKEN}" ] || fail "could not mint an API token"

# --- 3. one Keycloak identity per user, with its OIDC subject ---------------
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

# --- 4. the public OAuth2 application Decap signs in with -------------------
app_json="$(api "${FORGEJO_URL}/api/v1/user/applications/oauth2" | jq -c '.[]? | select(.name == "decap")' | head -1)"
if [ -z "${app_json}" ]; then
    app_json="$(api -X POST "${FORGEJO_URL}/api/v1/user/applications/oauth2" \
        -d "$(jq -nc --arg redirects "${redirects}" \
            '{name: "decap", redirect_uris: ($redirects | split(",")), confidential_client: false}')")"
fi
APP_ID="$(jq -r '.client_id' <<<"${app_json}")"
[ -n "${APP_ID}" ] && [ "${APP_ID}" != "null" ] || fail "could not create the Decap OAuth2 application"
echo "==> Decap application ${APP_ID}"

# --- 5. one site repository per user, seeded from the website template -------
echo "==> Sites"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

for username in $(jq -r '.[].username' <<<"${users_json}"); do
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
done

# --- 6. route /<user>/ to the sites service --------------------------------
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

# --- 6. hand the sync token and the user list to the sites app --------------
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" create secret generic sites-sync \
    --from-literal=token="${TOKEN}" \
    --from-literal=username=seed-bootstrap \
    --from-literal=users="$(awk '{printf "%s=%s ", $1, $2}' <<<"${slugs}")" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
echo "==> sites-sync secret updated"

echo "==> Done"
