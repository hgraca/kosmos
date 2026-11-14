#!/usr/bin/env bash
set -euo pipefail

get_secret_value() {
  local secret_name="$1"
  local secret_key="$2"
  local secret_value

  secret_value="$(kubectl --kubeconfig ".kube/config" -n "${KOSMOS_NAMESPACE:-kosmos}" get secret "$secret_name" -o "jsonpath={.data.$secret_key}" 2>/dev/null | base64 -d 2>/dev/null || true)"
  printf '%s' "$secret_value"
}

secret_exists() {
  local secret_name="$1"

  kubectl --kubeconfig ".kube/config" -n "${KOSMOS_NAMESPACE:-kosmos}" get secret "$secret_name" >/dev/null 2>&1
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

garage_webui_secret_name="garage-webui-credentials"
garage_webui_auth_secret="$(get_secret_value "$garage_webui_secret_name" "auth-user-pass")"
garage_webui_username_fallback="${GARAGE_WEBUI_AUTH_USER:-}"
garage_webui_password_fallback="${GARAGE_WEBUI_AUTH_PASSWORD:-}"

if [ -n "$garage_webui_auth_secret" ] && [[ "$garage_webui_auth_secret" == *:* ]]; then
  # Secret contains a full htpasswd string (user:bcrypt-hash) — extract just the username
  garage_webui_username="${garage_webui_auth_secret%%:*}"
  garage_webui_password="<bcrypt hash>"
elif [ -n "$garage_webui_auth_secret" ]; then
  # Secret exists but is not in user:hash format — show it as-is for username
  garage_webui_username="$garage_webui_auth_secret"
  garage_webui_password="<bcrypt hash>"
else
  garage_webui_username="${garage_webui_username_fallback:-<set in secret>}"
  if is_placeholder_value "$garage_webui_password_fallback" || [ -z "$garage_webui_password_fallback" ]; then
    garage_webui_password="<set in secret>"
  else
    garage_webui_password="$garage_webui_password_fallback"
  fi
fi

printf 'Service URLs:\n'

printf '  Garage Web UI:     https://garage.kosmos.local\n'
printf '  Keycloak:          https://auth.kosmos.local\n'
printf '  Forgejo:           https://git.kosmos.local\n'
printf '  Traefik Dashboard: https://traefik.kosmos.local/dashboard/\n'
printf '\n'
printf '| %-12s | %-20s | %-32s | %-32s |\n' "application" "credential" "username" "password"
printf '|-%-12s-|-%-20s-|-%-32s-|-%-32s-|\n' "------------" "--------------------" "--------------------------------" "--------------------------------"

print_row "Valkey" "admin" "$valkey_admin_username" "$valkey_admin_password"
print_row "PostgreSQL" "Superuser" "$postgresql_username" "$postgresql_password"
# Two identities share one password: the master-realm admin opens the Keycloak
# console, the realm admin is the platform user every application signs in as.
print_row "Keycloak" "Platform admin" "${KEYCLOAK_REALM_ADMIN_USERNAME:-kosmos-admin}" "$keycloak_admin_password"
print_row "Keycloak" "Console admin" "$keycloak_admin_username" "$keycloak_admin_password"
print_row "Garage" "Admin Token" "$garage_admin_token" "<n/a>"
print_row "Garage UI" "Admin" "$garage_webui_username" "$garage_webui_password"
