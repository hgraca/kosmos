#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "APPLY SUMMARY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating apply summary: credentials and URLs at end of make apply"

MAKEFILE_PATH="Makefile"
CONSOLIDATED_SCRIPT="src/scripts/show-credentials.sh"

# ─── Test 1: Makefile wiring ────────────────────────────────────────────────

echo "      - checking apply target calls \$(MAKE) creds after 'K3s configs applied'"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

apply_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^apply:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$apply_target_body" ]; then
  fail "Could not read apply target body from Makefile"
fi

if ! grep -Eq '\$\(MAKE\) creds' <<<"$apply_target_body"; then
  fail "apply target does not call \$(MAKE) creds"
fi

# Verify $(MAKE) creds appears after the "K3s configs applied" message
k3s_applied_line="$(grep -n 'K3s configs applied' "$MAKEFILE_PATH" | head -1 | cut -d: -f1 || true)"
make_creds_line="$(grep -n '\$(MAKE) creds' "$MAKEFILE_PATH" | head -1 | cut -d: -f1 || true)"

if [ -z "$k3s_applied_line" ]; then
  fail "Makefile does not contain the 'K3s configs applied' message"
fi

if [ -z "$make_creds_line" ]; then
  fail "Makefile does not contain a \$(MAKE) creds call"
fi

if [ "$make_creds_line" -le "$k3s_applied_line" ]; then
  fail "\$(MAKE) creds (line $make_creds_line) must appear AFTER 'K3s configs applied' (line $k3s_applied_line) in the apply target"
fi

# ─── Test 2: URLs section exists in show-credentials.sh ─────────────────────

echo "      - checking show-credentials.sh contains a Service URLs section"

if [ ! -x "$CONSOLIDATED_SCRIPT" ]; then
  fail "Missing executable consolidated credentials script at $CONSOLIDATED_SCRIPT"
fi

required_urls=(
  'https://kosmos.local'
  'https://authentik.kosmos.local'
  'https://traefik.kosmos.local/dashboard/'
)

for url in "${required_urls[@]}"; do
  if ! grep -Fq "$url" "$CONSOLIDATED_SCRIPT"; then
    fail "show-credentials.sh is missing required URL: $url"
  fi
done

# ─── Test 3: Script runtime output — URLs section present ───────────────────

echo "      - checking show-credentials.sh outputs a Service URLs section at runtime"

mkdir -p ".ai/tmp"
stub_bin_dir=".ai/tmp/apply-summary-test-bin"
mkdir -p "$stub_bin_dir"

cat > "$stub_bin_dir/kubectl" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$stub_bin_dir/kubectl"

script_output="$({
  PATH="$stub_bin_dir:$PATH" \
  KOSMOS_NAMESPACE="kosmos" \
  WORDPRESS_ADMIN_USER="wp-admin-user" \
  WORDPRESS_ADMIN_PASSWORD="wp-admin-pass" \
  WORDPRESS_DB_USER="wp-db-user" \
  WORDPRESS_DB_PASSWORD="wp-db-pass" \
  WORDPRESS_VALKEY_USERNAME="wp-valkey-user" \
  WORDPRESS_VALKEY_PASSWORD="wp-valkey-pass" \
  MARIADB_ROOT_PASSWORD="mariadb-root-pass" \
  VALKEY_ADMIN_PASSWORD="valkey-admin-pass" \
  AUTHENTIK_POSTGRESQL_USERNAME="authentik-pg-user" \
  AUTHENTIK_POSTGRESQL_PASSWORD="authentik-pg-pass" \
  AUTHENTIK_BOOTSTRAP_EMAIL="admin@authentik.local" \
  AUTHENTIK_BOOTSTRAP_PASSWORD="CHANGE_ME_AUTHENTIK_BOOTSTRAP_PASSWORD" \
  "$CONSOLIDATED_SCRIPT"
} || true)"

if [ -z "$script_output" ]; then
  fail "show-credentials.sh produced no output"
fi

# URLs must appear in the output
for url in "${required_urls[@]}"; do
  if ! grep -Fq "$url" <<<"$script_output"; then
    fail "show-credentials.sh output is missing required URL: $url"
  fi
done

# ─── Test 4: Credentials table still present in output ──────────────────────

echo "      - checking show-credentials.sh still outputs the credentials table"

if ! grep -Eiq 'application' <<<"$script_output"; then
  fail "show-credentials.sh output must include an application column/header"
fi

if ! grep -Eiq 'credential' <<<"$script_output"; then
  fail "show-credentials.sh output must include a credential column/header"
fi

if ! grep -Eiq 'username' <<<"$script_output"; then
  fail "show-credentials.sh output must include a username column/header"
fi

if ! grep -Eiq 'password' <<<"$script_output"; then
  fail "show-credentials.sh output must include a password column/header"
fi

# ─── Test 5: URLs section appears before credentials table ──────────────────

echo "      - checking URLs section appears before credentials table in output"

# Find the line number of the first URL and the header row
first_url_line="$(grep -n 'https://kosmos\.local' <<<"$script_output" | head -1 | cut -d: -f1 || true)"
header_line="$(grep -in 'application.*credential.*username.*password' <<<"$script_output" | head -1 | cut -d: -f1 || true)"

if [ -z "$first_url_line" ]; then
  fail "URLs section not found in output"
fi

if [ -z "$header_line" ]; then
  fail "Credentials table header not found in output"
fi

if [ "$first_url_line" -ge "$header_line" ]; then
  fail "URLs section (line $first_url_line) must appear BEFORE the credentials table header (line $header_line) in the output"
fi

echo "    - apply summary wiring and output are valid"
