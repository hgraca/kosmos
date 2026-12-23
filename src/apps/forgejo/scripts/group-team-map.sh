#!/usr/bin/env bash
# Prints Forgejo's static group-to-team map for the realm's declared
# organisations. Every page is read, so an organisation past the first one is
# never silently left unmapped.
set -euo pipefail

GROUP_PAGE=200
MAX_PAGES=100

fatal() {
    echo "FATAL: $1" >&2
    exit 1
}

# Origin and realm come from one declared issuer,
# so a host move cannot leave this on the old realm.
ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
if [[ ! "${ISSUER}" =~ ^https?://[^/[:space:]]+(/|$) ]]; then
    fatal "TALOS_CLOUD_ISSUER must be an absolute URL: ${ISSUER}"
fi
case "${ISSUER}" in
*\?* | *\#*) fatal "TALOS_CLOUD_ISSUER must not carry a query or fragment: ${ISSUER}" ;;
*/./* | */../* | */. | */..) fatal "TALOS_CLOUD_ISSUER must not contain dot segments: ${ISSUER}" ;;
esac
case "${ISSUER}" in
*/realms/*) ;;
*) fatal "TALOS_CLOUD_ISSUER must be a realm issuer (…/realms/<realm>): ${ISSUER}" ;;
esac
REALM="${ISSUER##*/realms/}"
case "${REALM}" in
"" | */*) fatal "TALOS_CLOUD_ISSUER must end at the realm name: ${ISSUER}" ;;
esac
AUTH_ORIGIN="${ISSUER%/realms/${REALM}}"

token="$(curl -sS --max-time 10 -X POST "${AUTH_ORIGIN}/realms/master/protocol/openid-connect/token" \
    --data-urlencode client_id=admin-cli \
    --data-urlencode "username=${KEYCLOAK_ADMIN_USERNAME:-}" \
    --data-urlencode "password=${KEYCLOAK_ADMIN_PASSWORD:-}" \
    --data-urlencode grant_type=password | jq -r '.access_token // empty')" \
    || fatal "cannot reach the realm's token endpoint"
[ -n "${token}" ] || fatal "cannot authenticate to the realm; org admin scope cannot be mapped"

groups='[]'
first=0
for _ in $(seq 1 "${MAX_PAGES}"); do
    page="$(curl -sS --max-time 10 --fail -H "Authorization: Bearer ${token}" \
        "${AUTH_ORIGIN}/admin/realms/${REALM}/groups?briefRepresentation=true&first=${first}&max=${GROUP_PAGE}")" \
        || fatal "cannot read the realm's groups; org admin scope cannot be mapped"
    groups="$(jq -c --argjson page "${page}" '. + $page' <<<"${groups}")" \
        || fatal "the realm's group list is not JSON"
    if [ "$(jq 'length' <<<"${page}")" -lt "${GROUP_PAGE}" ]; then
        jq -c -f "$(dirname "$0")/group-team-map.jq" <<<"${groups}"
        exit 0
    fi
    first=$((first + GROUP_PAGE))
done
fatal "the realm's group list did not end after ${MAX_PAGES} pages"
