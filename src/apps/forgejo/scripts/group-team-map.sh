#!/usr/bin/env bash
# Prints Forgejo's static group-to-team map for the realm's declared
# organisations. Every page is read, so an organisation past the first one is
# never silently left unmapped.
set -euo pipefail

REALM_URL="https://auth.kosmos.local"
GROUP_PAGE=200
MAX_PAGES=100

fatal() {
    echo "FATAL: $1" >&2
    exit 1
}

token="$(curl -sS --max-time 10 -X POST "${REALM_URL}/realms/master/protocol/openid-connect/token" \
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
        "${REALM_URL}/admin/realms/kosmos/groups?briefRepresentation=true&first=${first}&max=${GROUP_PAGE}")" \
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
