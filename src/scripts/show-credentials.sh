#!/usr/bin/env bash
set -euo pipefail

get_secret_value() {
  local secret_name="$1"
  local secret_key="$2"
  local secret_value

  secret_value="$(kubectl --kubeconfig ".kube/config" -n "${KOSMOS_NAMESPACE:-kosmos}" get secret "$secret_name" -o "jsonpath={.data.$secret_key}" 2>/dev/null | base64 -d 2>/dev/null || true)"
  printf '%s' "$secret_value"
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

mariadb_root_username="root"
mariadb_root_password="$(value_or_fallback "$(get_secret_value "mariadb-root-credentials" "root-password")" "${MARIADB_ROOT_PASSWORD:-}")"

valkey_admin_username="$(value_or_fallback "$(get_secret_value "valkey-admin-credentials" "username")" "admin")"
valkey_admin_password="$(value_or_fallback "$(get_secret_value "valkey-admin-credentials" "password")" "${VALKEY_ADMIN_PASSWORD:-}")"

authentik_postgresql_username="$(value_or_fallback "$(get_secret_value "authentik-postgresql-credentials" "username")" "${AUTHENTIK_POSTGRESQL_USERNAME:-}")"
authentik_postgresql_password="$(value_or_fallback "$(get_secret_value "authentik-postgresql-credentials" "password")" "${AUTHENTIK_POSTGRESQL_PASSWORD:-}")"

authentik_bootstrap_email="$(value_or_fallback "$(get_secret_value "authentik-bootstrap-credentials" "email")" "${AUTHENTIK_BOOTSTRAP_EMAIL:-}")"
authentik_bootstrap_password="$(value_or_fallback "$(get_secret_value "authentik-bootstrap-credentials" "password")" "${AUTHENTIK_BOOTSTRAP_PASSWORD:-}")"

printf '| %-12s | %-20s | %-32s | %-32s |\n' "application" "credential" "username" "password"
printf '|-%-12s-|-%-20s-|-%-32s-|-%-32s-|\n' "------------" "--------------------" "--------------------------------" "--------------------------------"

print_row "WordPress" "Admin" "$wordpress_admin_user" "$wordpress_admin_password"
print_row "WordPress" "DB" "$wordpress_db_username" "$wordpress_db_password"
print_row "WordPress" "Valkey" "$wordpress_valkey_username" "$wordpress_valkey_password"
print_row "MariaDB" "root" "$mariadb_root_username" "$mariadb_root_password"
print_row "Valkey" "admin" "$valkey_admin_username" "$valkey_admin_password"
print_row "Authentik" "PostgreSQL" "$authentik_postgresql_username" "$authentik_postgresql_password"
print_row "Authentik" "Bootstrap" "$authentik_bootstrap_email" "$authentik_bootstrap_password"
