#!/usr/bin/env bash
# Registers Keycloak as Forgejo's OAuth2 source. Idempotent: an existing source
# named keycloak is left alone, because Forgejo stores it in the database rather
# than in app.ini — changing it is `forgejo admin auth update-oauth`.
#
# Only the platform's admin group carries the instance flag; every other
# organisation's admins are mapped to that organisation and nothing more.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
# The sign-in button reads "Sign in with <this>": the organisation the user
# belongs to, not the product behind it.
IDENTITY_NAME="${FORGEJO_IDENTITY_NAME:-TalosCloud}"
# The realm's public issuer, as Keycloak publishes it: the forge must reach it
# over that same URL or the token's iss claim will not match.
ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
if [[ ! "${ISSUER}" =~ ^https?://[^/[:space:]]+(/|$) ]]; then
    echo "ERROR: TALOS_CLOUD_ISSUER must be an absolute URL: ${ISSUER}" >&2
    exit 1
fi
case "${ISSUER}" in
*\?* | *\#*) echo "ERROR: TALOS_CLOUD_ISSUER must not carry a query or fragment: ${ISSUER}" >&2; exit 1 ;;
*/./* | */../* | */. | */..) echo "ERROR: TALOS_CLOUD_ISSUER must not contain dot segments: ${ISSUER}" >&2; exit 1 ;;
esac
case "${ISSUER}" in
*/realms/*) ;;
*) echo "ERROR: TALOS_CLOUD_ISSUER must be a realm issuer (…/realms/<realm>): ${ISSUER}" >&2; exit 1 ;;
esac
case "${ISSUER##*/realms/}" in
"" | */*) echo "ERROR: TALOS_CLOUD_ISSUER must end at the realm name: ${ISSUER}" >&2; exit 1 ;;
esac
REALM="${ISSUER##*/realms/}"
ADMIN_GROUP="${FORGEJO_ADMIN_GROUP:-${REALM}-admins}"

for var in FORGEJO_OIDC_CLIENT_ID FORGEJO_OIDC_CLIENT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret FORGEJO_OIDC_CLIENT_SECRET || exit 1

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment forgejo || {
    echo "Forgejo deployment did not appear" >&2
    exit 1
}

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/forgejo --timeout=180s

# On a fresh cluster Keycloak's apply may still be importing the realm when this
# runs. The discovery URL is the readiness signal the provider needs, so wait for
# it instead of failing the whole apply.
code=""
for _ in $(seq 1 60); do
    code="$(curl -s -o /dev/null -w '%{http_code}' \
        "${ISSUER}/.well-known/openid-configuration" 2>/dev/null || true)"
    if [ "${code}" = "200" ]; then break; fi
    sleep 5
done
if [ "${code}" != "200" ]; then
    echo "Keycloak discovery did not answer (HTTP ${code:-none})" >&2
    exit 1
fi

existing="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/forgejo -- forgejo -w /data admin auth list 2>/dev/null || true)"
source_id="$(awk -v n="${IDENTITY_NAME}" '$2 == n {print $1; exit}' <<<"$existing")"
# A cluster registered under the earlier name is renamed in place.
[ -n "${source_id}" ] || source_id="$(awk '$2 == "keycloak" {print $1; exit}' <<<"$existing")"

# One `<org>-admins` group per declared organisation, mapped to that
# organisation's Owners team. Enumerated, never patterned: a later organisation
# can only ever match its own entry, so it never reaches another's scope.
GROUP_TEAM_MAP="$("$(dirname "$0")/group-team-map.sh")" || exit 1
if [ -z "${GROUP_TEAM_MAP}" ] || [ "${GROUP_TEAM_MAP}" = "{}" ]; then
    echo "FATAL: the realm declares no <org>-admins group" >&2
    exit 1
fi
MAP_ARGS=(--group-team-map "${GROUP_TEAM_MAP}")

# Editing app.ini cannot change a source Forgejo keeps in its database, so an
# existing one is updated in place. `add` is the fallback when the list raced a
# restart and came back empty.
ACTION="add-oauth"
if [ -n "$source_id" ]; then
    ACTION="update-oauth"
fi
ID_ARGS=()
if [ "$ACTION" = "update-oauth" ]; then
    ID_ARGS=(--id "$source_id")
fi

if ! out="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/forgejo -- \
    forgejo -w /data admin auth "$ACTION" "${ID_ARGS[@]}" \
    --name "${IDENTITY_NAME}" \
    --provider openidConnect \
    --key "$FORGEJO_OIDC_CLIENT_ID" \
    --secret "$FORGEJO_OIDC_CLIENT_SECRET" \
    --auto-discover-url "${ISSUER}/.well-known/openid-configuration" \
    --scopes "openid email profile groups" \
    --group-claim-name groups \
    --admin-group "${ADMIN_GROUP}" \
    "${MAP_ARGS[@]}" 2>&1)"; then
    if grep -Fq 'already exists' <<<"$out"; then
        echo "Keycloak authentication source already registered"
        exit 0
    fi
    printf '%s\n' "$out" >&2
    exit 1
fi

echo "Forgejo authentication source keycloak is in place"
