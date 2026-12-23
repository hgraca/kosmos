#!/usr/bin/env bash
# Adds or removes a branch instance's sign-in URLs on the shared realm.
#
# The identity provider is shared on purpose: a person signs in to a branch's
# site with the account they already have, so the client only has to learn one
# more host. Removing those URLs again is what makes a teardown complete.
#
#   qa-realm.sh add <slug>      the branch's callback and logout URLs
#   qa-realm.sh remove <slug>   take them away again
set -euo pipefail
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

action="${1:-}"
slug="${2:-}"

usage() {
    echo "usage: qa-realm.sh <add|remove> <slug>" >&2
    exit 2
}

case "$action" in
    add | remove) ;;
    *) usage ;;
esac
[ -n "$slug" ] || usage
case "$slug" in
    *[!a-z0-9-]* | -* | *-)
        echo "ERROR: not a branch slug: ${slug}" >&2
        exit 2
        ;;
esac

ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
REALM="${ISSUER##*/realms/}"
CLIENT="${TALOS_CLOUD_PORTAL_CLIENT:-sites}"
HOST="${slug}.${PLATFORM_DOMAIN}"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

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
case "${REALM}" in
"" | */*) fail "TALOS_CLOUD_ISSUER must end at the realm name: ${ISSUER}" ;;
esac
# Strip only the final suffix, so a prefix containing /realms/ survives.
BASE="${ISSUER%/realms/${REALM}}"

for var in KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_PASSWORD; do
    if [ -z "${!var:-}" ]; then
        fail "${var} must be set (the cluster's .env holds it)"
    fi
done

token="$(curl -sS --fail-with-body -X POST "${BASE}/realms/master/protocol/openid-connect/token" \
    -d client_id=admin-cli -d "username=${KEYCLOAK_ADMIN_USERNAME}" \
    -d "password=${KEYCLOAK_ADMIN_PASSWORD}" -d grant_type=password |
    jq -r '.access_token // empty')" || fail "could not reach ${BASE}"
[ -n "$token" ] || fail "the identity provider refused the platform administrator"

# An HTTP error has to fail here: a rejected update that exits 0 would report the
# branch's URLs as registered when they are not.
api() { curl -sS --fail-with-body -H "Authorization: Bearer ${token}" -H 'Content-Type: application/json' "$@"; }
ADMIN="${BASE}/admin/realms/${REALM}"

client_id="$(api "${ADMIN}/clients?clientId=${CLIENT}" | jq -r '.[0].id // empty')"
[ -n "$client_id" ] || fail "the ${REALM} realm has no ${CLIENT} client"

# The client is read, changed and written back whole, and the seed rewrites the
# same client every minute: a write that lost that race is not an update. So the
# result is read back, and a lost one is redone from a fresh copy.
applied=no
for attempt in 1 2 3; do
    current="$(api "${ADMIN}/clients/${client_id}")" || fail "could not read the ${CLIENT} client"

    updated="$(printf '%s' "$current" | jq -c --arg host "$HOST" --arg action "$action" '
        ["https://\($host)/", "https://www.\($host)/"] as $prefixes
        | ["https://\($host)/admin/auth/callback", "https://\($host)/login/callback",
           "https://www.\($host)/admin/auth/callback", "https://www.\($host)/login/callback"] as $adds
        | (def ours: . as $u | ($prefixes | any(.[]; . as $p | $u | startswith($p)));
           del(.access)
           | .redirectUris =
               (if $action == "add"
                then ((.redirectUris // []) + $adds | unique)
                else ((.redirectUris // []) | map(select(ours | not)))
                end)
           | .attributes = ((.attributes // {})
               | .["post.logout.redirect.uris"] =
                   (((.["post.logout.redirect.uris"] // "") | split("##") | map(select(length > 0)))
                    | if $action == "add" then (. + $prefixes | unique)
                      else (map(select(ours | not)))
                      end
                    | join("##"))))
    ')" || fail "could not build the ${CLIENT} client's new URLs"

    api -X PUT "${ADMIN}/clients/${client_id}" -d "$updated" -o /dev/null ||
        fail "could not update the ${CLIENT} client"

    fresh="$(api "${ADMIN}/clients/${client_id}")" || fail "could not re-read the ${CLIENT} client"
    # Both halves are read back: a callback without its logout URL would let a
    # person in and strand them at the end of the session.
    if printf '%s' "$fresh" | jq -e --arg host "$HOST" --arg action "$action" '
        ([.redirectUris[] | select(test("^https://(www\\.)?\($host)/"))] | length) as $seen
        | ([((.attributes // {})["post.logout.redirect.uris"] // "")
            | split("##") | .[] | select(test("^https://(www\\.)?\($host)/"))] | length) as $out
        | if $action == "add" then ($seen > 0 and $out > 0)
          else ($seen == 0 and $out == 0) end' >/dev/null; then
        applied=yes
        break
    fi
    [ "$attempt" -lt 3 ] || break
    echo "==> the ${CLIENT} client changed underneath the update; trying again" >&2
    sleep 2
done
[ "$applied" = yes ] ||
    fail "the ${CLIENT} client keeps losing ${HOST}: check whether the seed is rewriting it"

case "$action" in
    add) verb="added" ;;
    remove) verb="removed" ;;
esac

echo "==> ${verb} ${HOST} on the ${REALM} realm's ${CLIENT} client"
