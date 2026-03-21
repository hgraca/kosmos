#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

mkdir -p storage/logs
output_file="storage/logs/wordpress-credentials.txt"

db_name="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get secret wordpress-db-credentials -o jsonpath='{.data.database}' 2>/dev/null | base64 -d || true)"
db_user="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get secret wordpress-db-credentials -o jsonpath='{.data.username}' 2>/dev/null | base64 -d || true)"
db_password="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get secret wordpress-db-credentials -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)"
valkey_username="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get secret wordpress-valkey-credentials -o jsonpath='{.data.username}' 2>/dev/null | base64 -d || true)"
valkey_password="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get secret wordpress-valkey-credentials -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)"

if [ -z "$db_name" ]; then db_name="${WORDPRESS_DB_NAME:-}"; fi
if [ -z "$db_user" ]; then db_user="${WORDPRESS_DB_USER:-}"; fi
if [ -z "$db_password" ]; then db_password="${WORDPRESS_DB_PASSWORD:-}"; fi
if [ -z "$valkey_username" ]; then valkey_username="${WORDPRESS_VALKEY_USERNAME:-}"; fi
if [ -z "$valkey_password" ]; then valkey_password="${WORDPRESS_VALKEY_PASSWORD:-}"; fi

printf "WordPress URL: https://www.kosmos.local
WordPress Admin User: %s
WordPress Admin Email: %s
WordPress Admin Password: %s
WordPress DB Name: %s
WordPress DB User: %s
WordPress DB Password: %s
WordPress Valkey Username: %s
WordPress Valkey Password: %s
" "${WORDPRESS_ADMIN_USER:-}" "${WORDPRESS_ADMIN_EMAIL:-}" "${WORDPRESS_ADMIN_PASSWORD:-}" "$db_name" "$db_user" "$db_password" "$valkey_username" "$valkey_password" > "$output_file"

printf "

Credentials:
"
cat "$output_file"
