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

wordpress_admin_user="${WORDPRESS_ADMIN_USER:-}"
wordpress_admin_password="${WORDPRESS_ADMIN_PASSWORD:-}"

wordpress_db_username="$(value_or_fallback "$(get_secret_value "wordpress-db-credentials" "username")" "${WORDPRESS_DB_USER:-}")"
wordpress_db_password="$(value_or_fallback "$(get_secret_value "wordpress-db-credentials" "password")" "${WORDPRESS_DB_PASSWORD:-}")"

wordpress_valkey_username="$(value_or_fallback "$(get_secret_value "wordpress-valkey-credentials" "username")" "${WORDPRESS_VALKEY_USERNAME:-}")"
wordpress_valkey_password="$(value_or_fallback "$(get_secret_value "wordpress-valkey-credentials" "password")" "${WORDPRESS_VALKEY_PASSWORD:-}")"

wordpress_oidc_issuer="$(value_or_fallback "$(get_secret_value "wordpress-oidc-credentials" "issuer")" "${WORDPRESS_OIDC_ISSUER:-}")"
wordpress_oidc_client_id="$(value_or_fallback "$(get_secret_value "wordpress-oidc-credentials" "clientId")" "${WORDPRESS_OIDC_CLIENT_ID:-}")"
wordpress_oidc_client_secret="$(value_or_fallback "$(get_secret_value "wordpress-oidc-credentials" "clientSecret")" "${WORDPRESS_OIDC_CLIENT_SECRET:-}")"

mariadb_root_username="root"
mariadb_root_password="$(value_or_fallback "$(get_secret_value "mariadb-root-credentials" "root-password")" "${MARIADB_ROOT_PASSWORD:-}")"

valkey_admin_username="$(value_or_fallback "$(get_secret_value "valkey-admin-credentials" "username")" "admin")"
valkey_admin_password="$(value_or_fallback "$(get_secret_value "valkey-admin-credentials" "password")" "${VALKEY_ADMIN_PASSWORD:-}")"

authentik_postgresql_username="$(value_or_fallback "$(get_secret_value "authentik-postgresql-credentials" "username")" "${AUTHENTIK_POSTGRESQL_USERNAME:-}")"
authentik_postgresql_password="$(value_or_fallback "$(get_secret_value "authentik-postgresql-credentials" "password")" "${AUTHENTIK_POSTGRESQL_PASSWORD:-}")"

authentik_bootstrap_secret_name="authentik-bootstrap-credentials"
authentik_bootstrap_secret_exists="false"
if secret_exists "$authentik_bootstrap_secret_name"; then
  authentik_bootstrap_secret_exists="true"
fi

authentik_bootstrap_email_secret="$(get_secret_value "$authentik_bootstrap_secret_name" "email")"
authentik_bootstrap_password_secret="$(get_secret_value "$authentik_bootstrap_secret_name" "password")"
authentik_bootstrap_email_fallback="${AUTHENTIK_BOOTSTRAP_EMAIL:-}"
authentik_bootstrap_password_fallback="${AUTHENTIK_BOOTSTRAP_PASSWORD:-}"

if [ -n "$authentik_bootstrap_email_secret" ]; then
  authentik_bootstrap_email="$authentik_bootstrap_email_secret"
elif [ "$authentik_bootstrap_secret_exists" != "true" ] || is_placeholder_value "$authentik_bootstrap_email_fallback"; then
  authentik_bootstrap_email="<set in secret>"
else
  authentik_bootstrap_email="$authentik_bootstrap_email_fallback"
fi

if [ -n "$authentik_bootstrap_password_secret" ]; then
  authentik_bootstrap_password="$authentik_bootstrap_password_secret"
elif [ "$authentik_bootstrap_secret_exists" != "true" ] || is_placeholder_value "$authentik_bootstrap_password_fallback"; then
  authentik_bootstrap_password="<set in secret>"
else
  authentik_bootstrap_password="$authentik_bootstrap_password_fallback"
fi

user1_email="${AUTHENTIK_USER1_EMAIL:-}"
user1_password="${AUTHENTIK_USER1_PASSWORD:-}"
user2_email="${AUTHENTIK_USER2_EMAIL:-}"
user2_password="${AUTHENTIK_USER2_PASSWORD:-}"

grafana_admin_secret_name="grafana-admin-credentials"
grafana_admin_secret_exists="false"
if secret_exists "$grafana_admin_secret_name"; then
  grafana_admin_secret_exists="true"
fi

grafana_admin_username_secret="$(get_secret_value "$grafana_admin_secret_name" "username")"
grafana_admin_password_secret="$(get_secret_value "$grafana_admin_secret_name" "password")"
grafana_admin_username_fallback="${GRAFANA_ADMIN_USER:-}"
grafana_admin_password_fallback="${GRAFANA_ADMIN_PASSWORD:-}"

if [ -n "$grafana_admin_username_secret" ]; then
  grafana_admin_username="$grafana_admin_username_secret"
elif [ "$grafana_admin_secret_exists" != "true" ] || is_placeholder_value "$grafana_admin_username_fallback"; then
  grafana_admin_username="<set in secret>"
else
  grafana_admin_username="$grafana_admin_username_fallback"
fi

if [ -n "$grafana_admin_password_secret" ]; then
  grafana_admin_password="$grafana_admin_password_secret"
elif [ "$grafana_admin_secret_exists" != "true" ] || is_placeholder_value "$grafana_admin_password_fallback"; then
  grafana_admin_password="<set in secret>"
else
  grafana_admin_password="$grafana_admin_password_fallback"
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

if is_placeholder_value "$user1_password"; then
  user1_password="<set in .env>"
fi
if is_placeholder_value "$user2_password"; then
  user2_password="<set in .env>"
fi

printf 'Service URLs:\n'
printf '  WordPress:         https://kosmos.local\n'
printf '  Authentik:         https://authentik.kosmos.local\n'
printf '  Garage Web UI:     https://garage.kosmos.local\n'
printf '  Grafana:           https://grafana.kosmos.local\n'
printf '  Traefik Dashboard: https://traefik.kosmos.local/dashboard/\n'
printf '\n'
printf '| %-12s | %-20s | %-32s | %-32s |\n' "application" "credential" "username" "password"
printf '|-%-12s-|-%-20s-|-%-32s-|-%-32s-|\n' "------------" "--------------------" "--------------------------------" "--------------------------------"

print_row "WordPress" "Admin" "$wordpress_admin_user" "$wordpress_admin_password"
print_row "WordPress" "DB" "$wordpress_db_username" "$wordpress_db_password"
print_row "WordPress" "Valkey" "$wordpress_valkey_username" "$wordpress_valkey_password"
print_row "WordPress" "OIDC Issuer" "$wordpress_oidc_issuer" "<set in secret>"
print_row "WordPress" "OIDC Client ID" "$wordpress_oidc_client_id" "<set in secret>"
print_row "WordPress" "OIDC Client Secret" "<set in secret>" "$wordpress_oidc_client_secret"
print_row "MariaDB" "root" "$mariadb_root_username" "$mariadb_root_password"
print_row "Valkey" "admin" "$valkey_admin_username" "$valkey_admin_password"
print_row "Authentik" "PostgreSQL" "$authentik_postgresql_username" "$authentik_postgresql_password"
print_row "Authentik" "Bootstrap" "$authentik_bootstrap_email" "$authentik_bootstrap_password"
print_row "Authentik" "User 1" "$user1_email" "$user1_password"
print_row "Authentik" "User 2" "$user2_email" "$user2_password"
print_row "Garage" "Admin Token" "$garage_admin_token" "<n/a>"
print_row "Garage UI" "Admin" "$garage_webui_username" "$garage_webui_password"
print_row "Grafana" "Admin" "$grafana_admin_username" "$grafana_admin_password"
