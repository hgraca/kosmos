#!/usr/bin/env bash
# Resets every declared realm user's password to the rendered template value:
# the username under TALOS_CLOUD_ENV=local or demo, the `.env` password elsewhere. The seeder
# leaves an existing user's password alone, so this is how the fixture
# credentials are restored after a member changed one.
#
# The caller is the session service's own client (realm-management
# manage-users), not the bootstrap admin: the bootstrap variables only create
# the admin at first start, so a rotated KEYCLOAK_ADMIN_PASSWORD would not
# authenticate against an existing Keycloak.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set}"
case "${ISSUER}" in
*/realms/*) ;;
*)
    echo "FATAL: TALOS_CLOUD_ISSUER must be a realm issuer: ${ISSUER}" >&2
    exit 1
    ;;
esac
REALM="${ISSUER##*/realms/}"
if [ "${REALM}" != "${PLATFORM_NAME:-talos-cloud}" ]; then
    echo "FATAL: TALOS_CLOUD_ISSUER must name the imported realm ${PLATFORM_NAME:-talos-cloud}" >&2
    exit 1
fi
AUTH_ORIGIN="${ISSUER%/realms/${REALM}}"

rendered="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-users.XXXXXX.json")"
trap 'rm -f "$rendered"' EXIT
src/apps/keycloak/scripts/render-realm.sh "$rendered"

client_id="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get secret sites-sessions \
    -o jsonpath='{.data.client-id}' | base64 -d)"
client_secret="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get secret sites-sessions \
    -o jsonpath='{.data.client-secret}' | base64 -d)"
if [ -z "${client_id}" ] || [ -z "${client_secret}" ]; then
    echo "FATAL: the sites-sessions secret carries no client credentials" >&2
    exit 1
fi

token="$(curl -sS -X POST "${AUTH_ORIGIN}/realms/${REALM}/protocol/openid-connect/token" \
    -d grant_type=client_credentials -d "client_id=${client_id}" \
    -d "client_secret=${client_secret}" -d scope=roles | jq -r '.access_token // empty')"
[ -n "${token}" ] || {
    echo "FATAL: the session service client could not authenticate" >&2
    exit 1
}

while IFS=$'\t' read -r user password; do
    [ -n "${user}" ] || continue
    # `username` is a substring match unless `exact=true`; the jq filter pins
    # the identity too, so user1 can never reset user10's password.
    uid="$(curl -sS -f -H "Authorization: Bearer ${token}" \
        --get --data-urlencode "username=${user}" --data-urlencode "exact=true" \
        "${AUTH_ORIGIN}/admin/realms/${REALM}/users" |
        jq -r --arg u "${user}" '[.[] | select(.username == $u)][0].id // empty')"
    [ -n "${uid}" ] || {
        echo "FATAL: no realm user named ${user}" >&2
        exit 1
    }
    curl -sS -f -o /dev/null -X PUT -H "Authorization: Bearer ${token}" \
        -H 'content-type: application/json' \
        -d "$(jq -nc --arg p "${password}" '{type: "password", value: $p, temporary: false}')" \
        "${AUTH_ORIGIN}/admin/realms/${REALM}/users/${uid}/reset-password"
    echo "    reset ${user}"
done < <(jq -r '.users[] | select(.serviceAccountClientId == null)
    | select(.username != null and .credentials[0].value != null)
    | "\(.username)\t\(.credentials[0].value)"' "$rendered")
