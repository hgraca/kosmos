#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "CONSOLIDATED CREDENTIALS TARGET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating consolidated credentials target"

MAKEFILE_PATH="Makefile"
CONSOLIDATED_SCRIPT="src/scripts/show-credentials.sh"
WORDPRESS_HELPER_SCRIPT="src/apps/wordpress/scripts/show-credentials.sh"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

echo "      - checking make creds target wiring"
creds_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^creds:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$creds_target_body" ]; then
  fail "Could not read creds target body from Makefile"
fi

if ! grep -Eq 'src/scripts/show-credentials\.sh' <<<"$creds_target_body"; then
  fail "Makefile creds target is not wired to src/scripts/show-credentials.sh"
fi

if grep -Eq 'src/apps/wordpress/scripts/show-credentials\.sh' <<<"$creds_target_body"; then
  fail "Makefile creds target still calls the WordPress-only credentials script directly"
fi

echo "      - checking consolidated script existence and executability"
if [ ! -x "$CONSOLIDATED_SCRIPT" ]; then
  fail "Missing executable consolidated credentials script at $CONSOLIDATED_SCRIPT"
fi

echo "      - checking script contract for secret-first with env fallback"
if ! grep -Fq 'kubectl --kubeconfig ".kube/config" -n "${KOSMOS_NAMESPACE:-kosmos}"' "$CONSOLIDATED_SCRIPT"; then
  fail "Consolidated script must query Kubernetes secrets using kubectl with namespace fallback"
fi

required_secret_tokens=(
  'wordpress-db-credentials'
  'wordpress-valkey-credentials'
  'mariadb-root-credentials'
  'valkey-admin-credentials'
  'authentik-postgresql-credentials'
  'authentik-bootstrap-credentials'
  'grafana-admin-credentials'
  'garage-credentials'
  'garage-webui-credentials'
)

for token in "${required_secret_tokens[@]}"; do
  if ! grep -Fq "$token" "$CONSOLIDATED_SCRIPT"; then
    fail "Consolidated script is missing required secret token: $token"
  fi
done

required_env_fallback_keys=(
  'WORDPRESS_ADMIN_USER'
  'WORDPRESS_ADMIN_PASSWORD'
  'WORDPRESS_DB_USER'
  'WORDPRESS_DB_PASSWORD'
  'WORDPRESS_VALKEY_USERNAME'
  'WORDPRESS_VALKEY_PASSWORD'
  'MARIADB_ROOT_PASSWORD'
  'VALKEY_ADMIN_PASSWORD'
  'AUTHENTIK_POSTGRESQL_USERNAME'
  'AUTHENTIK_POSTGRESQL_PASSWORD'
  'AUTHENTIK_BOOTSTRAP_EMAIL'
  'AUTHENTIK_BOOTSTRAP_PASSWORD'
  'AUTHENTIK_USER1_EMAIL'
  'AUTHENTIK_USER1_PASSWORD'
  'AUTHENTIK_USER2_EMAIL'
  'AUTHENTIK_USER2_PASSWORD'
  'GRAFANA_ADMIN_USER'
  'GRAFANA_ADMIN_PASSWORD'
  'GARAGE_ADMIN_TOKEN'
  'GARAGE_WEBUI_AUTH_USER'
  'GARAGE_WEBUI_AUTH_PASSWORD'
)

for key in "${required_env_fallback_keys[@]}"; do
  if ! grep -Fq "$key" "$CONSOLIDATED_SCRIPT"; then
    fail "Consolidated script is missing required env fallback key: $key"
  fi
done

echo "      - checking table-like output and required credential rows"
mkdir -p ".ai/tmp"
stub_bin_dir=".ai/tmp/consolidated-creds-test-bin"
mkdir -p "$stub_bin_dir"

cat > "$stub_bin_dir/kubectl" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$stub_bin_dir/kubectl"

script_output="$({
  PATH="$stub_bin_dir:$PATH" \
  KOSMOS_NAMESPACE="kosmos" \
  WORDPRESS_ADMIN_USER="wp-admin-user-fallback" \
  WORDPRESS_ADMIN_PASSWORD="wp-admin-pass-fallback" \
  WORDPRESS_DB_USER="wp-db-user-fallback" \
  WORDPRESS_DB_PASSWORD="wp-db-pass-fallback" \
  WORDPRESS_VALKEY_USERNAME="wp-valkey-user-fallback" \
  WORDPRESS_VALKEY_PASSWORD="wp-valkey-pass-fallback" \
  MARIADB_ROOT_PASSWORD="mariadb-root-pass-fallback" \
  VALKEY_ADMIN_PASSWORD="valkey-admin-pass-fallback" \
  AUTHENTIK_POSTGRESQL_USERNAME="authentik-pg-user-fallback" \
  AUTHENTIK_POSTGRESQL_PASSWORD="authentik-pg-pass-fallback" \
  AUTHENTIK_BOOTSTRAP_EMAIL="admin@authentik.local" \
  AUTHENTIK_BOOTSTRAP_PASSWORD="CHANGE_ME_AUTHENTIK_BOOTSTRAP_PASSWORD" \
  AUTHENTIK_USER1_EMAIL="user1-test@kosmos.local" \
  AUTHENTIK_USER1_PASSWORD="CHANGE_ME_AUTHENTIK_USER1_PASSWORD" \
  AUTHENTIK_USER2_EMAIL="user2-test@kosmos.local" \
  AUTHENTIK_USER2_PASSWORD="user2-test-pass" \
  GRAFANA_ADMIN_USER="grafana-admin-user-fallback" \
  GRAFANA_ADMIN_PASSWORD="CHANGE_ME_GRAFANA_ADMIN_PASSWORD" \
  GARAGE_ADMIN_TOKEN="CHANGE_ME_GARAGE_ADMIN_TOKEN" \
  GARAGE_WEBUI_AUTH_USER="garage-webui-user-fallback" \
  GARAGE_WEBUI_AUTH_PASSWORD="CHANGE_ME_GARAGE_WEBUI_AUTH_PASSWORD" \
  "$CONSOLIDATED_SCRIPT"
} || true)"

if [ -z "$script_output" ]; then
  fail "Consolidated script produced no output"
fi

if ! grep -Eiq 'application' <<<"$script_output"; then
  fail "Consolidated output must include an application column/header"
fi

if ! grep -Eiq 'credential' <<<"$script_output"; then
  fail "Consolidated output must include a credential column/header"
fi

if ! grep -Eiq 'username' <<<"$script_output"; then
  fail "Consolidated output must include a username column/header"
fi

if ! grep -Eiq 'password' <<<"$script_output"; then
  fail "Consolidated output must include a password column/header"
fi

required_row_labels=(
  'WordPress.*Admin'
  'WordPress.*DB'
  'WordPress.*Valkey'
  'MariaDB.*root'
  'Valkey.*admin'
  'Authentik.*PostgreSQL'
  'Authentik.*Bootstrap'
  'Authentik.*User 1'
  'Authentik.*User 2'
  'Grafana.*Admin'
  'Garage.*Admin Token'
  'Garage UI.*Admin'
)

for row_pattern in "${required_row_labels[@]}"; do
  if ! grep -Eiq "$row_pattern" <<<"$script_output"; then
    fail "Consolidated output is missing required row pattern: $row_pattern"
  fi
done

required_fallback_values=(
  'wp-admin-user-fallback'
  'wp-admin-pass-fallback'
  'wp-db-user-fallback'
  'wp-db-pass-fallback'
  'wp-valkey-user-fallback'
  'wp-valkey-pass-fallback'
  'mariadb-root-pass-fallback'
  'valkey-admin-pass-fallback'
  'authentik-pg-user-fallback'
  'authentik-pg-pass-fallback'
  'user1-test@kosmos.local'
  'user2-test@kosmos.local'
  'user2-test-pass'
  'garage-webui-user-fallback'
)

for value in "${required_fallback_values[@]}"; do
  if ! grep -Fq "$value" <<<"$script_output"; then
    fail "Consolidated output is missing fallback value from environment: $value"
  fi
done

if grep -Fq 'CHANGE_ME_AUTHENTIK_BOOTSTRAP_PASSWORD' <<<"$script_output"; then
  fail "Authentik bootstrap row must not expose placeholder fallback password"
fi

if ! grep -Eiq 'Authentik.*Bootstrap.*<set in secret>.*<set in secret>' <<<"$script_output"; then
  fail "Authentik bootstrap row must be explicitly marked non-operational when secret is missing"
fi

if grep -Fq 'CHANGE_ME_GRAFANA_ADMIN_PASSWORD' <<<"$script_output"; then
  fail "Grafana admin row must not expose placeholder fallback password"
fi

if ! grep -Eiq 'Grafana.*Admin.*<set in secret>' <<<"$script_output"; then
  fail "Grafana admin row must be explicitly marked non-operational when secret is missing"
fi

if grep -Fq 'CHANGE_ME_GARAGE_WEBUI_AUTH_PASSWORD' <<<"$script_output"; then
  fail "Garage UI admin row must not expose placeholder fallback password"
fi

if ! grep -Eiq 'Garage UI.*Admin.*<set in secret>' <<<"$script_output"; then
  fail "Garage UI admin row must be explicitly marked non-operational when secret is missing"
fi

if grep -Fq 'CHANGE_ME_GARAGE_ADMIN_TOKEN' <<<"$script_output"; then
  fail "Garage admin token row must not expose placeholder fallback value"
fi

if ! grep -Eiq 'Garage.*Admin Token.*<set in secret>' <<<"$script_output"; then
  fail "Garage admin token row must be explicitly marked non-operational when secret is missing"
fi

if grep -Fq 'CHANGE_ME_AUTHENTIK_USER1_PASSWORD' <<<"$script_output"; then
  fail "Authentik User 1 row must not expose placeholder fallback password"
fi

if ! grep -Eiq 'Authentik.*User 1.*<set in .env>' <<<"$script_output"; then
  fail "Authentik User 1 row must show '<set in .env>' when password is a placeholder"
fi

echo "      - checking legacy wordpress helper remains executable"
if [ ! -x "$WORDPRESS_HELPER_SCRIPT" ]; then
  fail "WordPress helper script must exist and remain executable: $WORDPRESS_HELPER_SCRIPT"
fi

echo "      - checking Service URLs section includes garage.kosmos.local"
if ! grep -Fq 'garage.kosmos.local' <<<"$script_output"; then
  fail "Consolidated output Service URLs section must include 'garage.kosmos.local'"
fi

echo "    - consolidated credentials target is valid"
