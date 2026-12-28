#!/usr/bin/env bash
set -euo pipefail

PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

get_secret_value() {
  local secret_name="$1"
  local secret_key="$2"
  local secret_value

  secret_value="$(kubectl --kubeconfig ".kube/config" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" get secret "$secret_name" -o "jsonpath={.data.$secret_key}" 2>/dev/null | base64 -d 2>/dev/null || true)"
  printf '%s' "$secret_value"
}

secret_exists() {
  local secret_name="$1"

  kubectl --kubeconfig ".kube/config" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" get secret "$secret_name" >/dev/null 2>&1
}

value_or_fallback() {
  local preferred_value="$1"
  local fallback_value="$2"

  if [ -n "$preferred_value" ]; then
    printf '%s' "$preferred_value"
    return
  fi

  printf '%s' "$fallback_value"
}

is_placeholder_value() {
  local value="$1"

  [[ "$value" == CHANGE_ME* ]]
}

# A `.env` that merely copied the template carries a placeholder, not a secret.
env_password() {
  local value="$1"

  if [ -z "$value" ] || is_placeholder_value "$value"; then
    printf '<set in .env>'
    return
  fi

  printf '%s' "$value"
}

print_row() {
  local application="$1"
  local credential="$2"
  local username="$3"
  local password="$4"

  printf '| %-12s | %-20s | %-32s | %-32s |\n' "$application" "$credential" "$username" "$password"
}

valkey_admin_username="$(value_or_fallback "$(get_secret_value "valkey-admin-credentials" "username")" "admin")"
valkey_admin_password="$(value_or_fallback "$(get_secret_value "valkey-admin-credentials" "password")" "${VALKEY_ADMIN_PASSWORD:-}")"

postgresql_username="$(value_or_fallback "$(get_secret_value "postgresql-credentials" "user")" "postgres")"
postgresql_password="$(value_or_fallback "$(get_secret_value "postgresql-credentials" "password")" "${POSTGRESQL_PASSWORD:-}")"

keycloak_admin_username="$(value_or_fallback "$(get_secret_value "keycloak-bootstrap-credentials" "username")" "${KEYCLOAK_ADMIN_USERNAME:-}")"
keycloak_admin_password="$(value_or_fallback "$(get_secret_value "keycloak-bootstrap-credentials" "password")" "${KEYCLOAK_ADMIN_PASSWORD:-}")"

# Development passwords are the usernames themselves.
if [ "${TALOS_CLOUD_ENV:-local}" = "local" ]; then
  keycloak_realm_admin_password="${KEYCLOAK_REALM_ADMIN_USERNAME:-admin}"
  keycloak_admin_password="${KEYCLOAK_ADMIN_USERNAME:-realm-admin}"
  keycloak_user_password="${KEYCLOAK_USER_USERNAME:-user1@${PLATFORM_DOMAIN}}"
  keycloak_user2_password="${KEYCLOAK_USER2_USERNAME:-user2@${PLATFORM_DOMAIN}}"
else
  keycloak_realm_admin_password="$(env_password "${KEYCLOAK_REALM_ADMIN_PASSWORD:-}")"
  keycloak_user_password="$(env_password "${KEYCLOAK_USER_PASSWORD:-}")"
  keycloak_user2_password="$(env_password "${KEYCLOAK_USER2_PASSWORD:-}")"
fi

garage_admin_token_secret_name="garage-credentials"
garage_admin_token_secret_exists="false"
if secret_exists "$garage_admin_token_secret_name"; then
  garage_admin_token_secret_exists="true"
fi

garage_admin_token_secret="$(get_secret_value "$garage_admin_token_secret_name" "admin-token")"
garage_admin_token_fallback="${GARAGE_ADMIN_TOKEN:-}"

if [ -n "$garage_admin_token_secret" ]; then
  garage_admin_token="$garage_admin_token_secret"
elif [ "$garage_admin_token_secret_exists" != "true" ] || is_placeholder_value "$garage_admin_token_fallback"; then
  garage_admin_token="<set in secret>"
else
  garage_admin_token="$garage_admin_token_fallback"
fi

# The provider's address is the issuer's origin, not a second literal.
auth_origin="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
if [[ ! "${auth_origin}" =~ ^https?://[^/[:space:]]+(/|$) ]]; then
    echo "ERROR: TALOS_CLOUD_ISSUER must be an absolute URL: ${auth_origin}" >&2
    exit 1
fi
case "${auth_origin}" in
*\?* | *\#*) echo "ERROR: TALOS_CLOUD_ISSUER must not carry a query or fragment: ${auth_origin}" >&2; exit 1 ;;
*/./* | */../* | */. | */..) echo "ERROR: TALOS_CLOUD_ISSUER must not contain dot segments: ${auth_origin}" >&2; exit 1 ;;
esac
case "${auth_origin}" in
*/realms/*) ;;
*) echo "ERROR: TALOS_CLOUD_ISSUER must be a realm issuer (…/realms/<realm>): ${auth_origin}" >&2; exit 1 ;;
esac
realm="${auth_origin##*/realms/}"
case "${realm}" in
"" | */*) echo "ERROR: TALOS_CLOUD_ISSUER must end at the realm name: ${auth_origin}" >&2; exit 1 ;;
esac
auth_origin="${auth_origin%/realms/${realm}}"

printf 'Service URLs:\n'

printf '  Garage Web UI:     https://garage.%s (SSO — %s-admins only)\n' "$PLATFORM_DOMAIN" "$realm"
printf '  Keycloak:          %s\n' "$auth_origin"
printf '  Forgejo:           https://git.%s\n' "$PLATFORM_DOMAIN"
printf '  Nextcloud:         https://cloud.%s (SSO — the Keycloak account)\n' "$PLATFORM_DOMAIN"
printf '  Office:            https://office.%s (loaded by the drive, JWT-authorised)\n' "$PLATFORM_DOMAIN"
printf '  Diagramming:       https://drawio.%s (loaded by the drive, offline editor)\n' "$PLATFORM_DOMAIN"
printf '  Maps routing:      https://routing.%s (OSRM — car, bicycle, foot)\n' "$PLATFORM_DOMAIN"
printf '  Whiteboard:        https://whiteboard.%s (loaded by the drive, JWT-authorised)\n' "$PLATFORM_DOMAIN"
printf '  Talk signaling:    wss://signaling.%s (HPB; TURN/STUN on signaling.%s:3478)\n' "$PLATFORM_DOMAIN" "$PLATFORM_DOMAIN"
printf '  Traefik Dashboard: https://traefik.%s/dashboard/\n' "$PLATFORM_DOMAIN"
printf '\n'
printf '| %-12s | %-20s | %-32s | %-32s |\n' "application" "credential" "username" "password"
printf '|-%-12s-|-%-20s-|-%-32s-|-%-32s-|\n' "------------" "--------------------" "--------------------------------" "--------------------------------"

print_row "Valkey" "admin" "$valkey_admin_username" "$valkey_admin_password"
nextcloud_admin_username="$(value_or_fallback "$(get_secret_value "nextcloud-credentials" "nextcloud-username")" "${NEXTCLOUD_ADMIN_USERNAME:-admin}")"
nextcloud_admin_password="$(value_or_fallback "$(get_secret_value "nextcloud-credentials" "nextcloud-password")" "${NEXTCLOUD_ADMIN_PASSWORD:-}")"
print_row "Nextcloud" "Admin" "$nextcloud_admin_username" "$nextcloud_admin_password"
print_row "PostgreSQL" "Superuser" "$postgresql_username" "$postgresql_password"
# Two identities: the master-realm admin opens the Keycloak console, the realm
# admin is the platform user every application signs in as.
print_row "Keycloak" "Platform admin" "${KEYCLOAK_REALM_ADMIN_USERNAME:-admin}" "$keycloak_realm_admin_password"
print_row "Keycloak" "Console admin" "$keycloak_admin_username" "$keycloak_admin_password"
print_row "Keycloak" "Member" "${KEYCLOAK_USER_USERNAME:-user1@${PLATFORM_DOMAIN}}" "$keycloak_user_password"
print_row "Keycloak" "Member 2" "${KEYCLOAK_USER2_USERNAME:-user2@${PLATFORM_DOMAIN}}" "$keycloak_user2_password"
print_row "Garage" "Admin Token" "$garage_admin_token" "<n/a>"

# One S3 key per user, scoped to a bucket of their own. The secret lives in
# `s3-member-<slug>`, so a new user adds a row without touching this script.
s3_slugs="$(kubectl --kubeconfig ".kube/config" -n "${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}" \
    get secrets -o name 2>/dev/null | sed -n 's|^secret/s3-member-||p' | sort || true)"
if [ -n "$s3_slugs" ]; then
  printf '\nPer-user S3 access — bucket <uuid>-<label>, endpoint https://s3.%s:\n' "$PLATFORM_DOMAIN"
  while read -r slug; do
    [ -n "$slug" ] || continue
    printf '  %s\n' "$(value_or_fallback "$(get_secret_value "s3-member-$slug" bucket)" "<uuid>-default")"
    printf '    access key  %s\n' "$(value_or_fallback "$(get_secret_value "s3-member-$slug" access-key-id)" "<set in secret>")"
    printf '    secret key  %s\n' "$(value_or_fallback "$(get_secret_value "s3-member-$slug" secret-access-key)" "<set in secret>")"
  done <<<"$s3_slugs"
fi
