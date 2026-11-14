#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "CONSOLIDATED CREDENTIALS TARGET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating consolidated credentials target"

MAKEFILE_PATH="Makefile"
CONSOLIDATED_SCRIPT="src/scripts/show-credentials.sh"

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


echo "      - checking consolidated script existence and executability"
if [ ! -x "$CONSOLIDATED_SCRIPT" ]; then
  fail "Missing executable consolidated credentials script at $CONSOLIDATED_SCRIPT"
fi

echo "      - checking script contract for secret-first with env fallback"
if ! grep -Fq 'kubectl --kubeconfig ".kube/config" -n "${KOSMOS_NAMESPACE:-kosmos}"' "$CONSOLIDATED_SCRIPT"; then
  fail "Consolidated script must query Kubernetes secrets using kubectl with namespace fallback"
fi

required_secret_tokens=(
  'valkey-admin-credentials'
  'keycloak-bootstrap-credentials'
  'postgresql-credentials'
  'garage-credentials'
  'garage-webui-credentials'
)

for token in "${required_secret_tokens[@]}"; do
  if ! grep -Fq "$token" "$CONSOLIDATED_SCRIPT"; then
    fail "Consolidated script is missing required secret token: $token"
  fi
done

required_env_fallback_keys=(
  'VALKEY_ADMIN_PASSWORD'
  'KEYCLOAK_ADMIN_USERNAME'
  'KEYCLOAK_ADMIN_PASSWORD'
  'POSTGRESQL_PASSWORD'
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
  VALKEY_ADMIN_PASSWORD="valkey-admin-pass-fallback" \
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
  'Valkey.*admin'
  'Keycloak.*Admin'
  'PostgreSQL.*Superuser'
  'Garage.*Admin Token'
  'Garage UI.*Admin'
)

for row_pattern in "${required_row_labels[@]}"; do
  if ! grep -Eiq "$row_pattern" <<<"$script_output"; then
    fail "Consolidated output is missing required row pattern: $row_pattern"
  fi
done

required_fallback_values=(
  'valkey-admin-pass-fallback'
  'garage-webui-user-fallback'
)

for value in "${required_fallback_values[@]}"; do
  if ! grep -Fq "$value" <<<"$script_output"; then
    fail "Consolidated output is missing fallback value from environment: $value"
  fi
done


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



echo "      - checking Service URLs section includes garage.kosmos.local"
if ! grep -Fq 'garage.kosmos.local' <<<"$script_output"; then
  fail "Consolidated output Service URLs section must include 'garage.kosmos.local'"
fi

echo "    - consolidated credentials target is valid"
