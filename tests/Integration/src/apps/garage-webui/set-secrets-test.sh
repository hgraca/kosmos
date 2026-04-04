#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE-WEBUI SET-SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage-webui set-secrets script, env template, and credentials reporting"

SET_SECRETS_SCRIPT="src/apps/garage-webui/scripts/set-secrets.sh"
ENV_TEMPLATE_FILE=".env.dist"
SHOW_CREDENTIALS_SCRIPT="src/scripts/show-credentials.sh"

# ============================================================================
# Test 1: set-secrets.sh exists and is executable
# ============================================================================
echo "      - checking set-secrets.sh exists and is executable"
if [ ! -f "$SET_SECRETS_SCRIPT" ]; then
  fail "Missing garage-webui set-secrets script: $SET_SECRETS_SCRIPT"
fi

if [ ! -x "$SET_SECRETS_SCRIPT" ]; then
  fail "Garage-webui set-secrets script is not executable: $SET_SECRETS_SCRIPT"
fi

# ============================================================================
# Test 2: Script uses set -euo pipefail
# ============================================================================
echo "      - checking script uses set -euo pipefail"
if ! grep -Fq 'set -euo pipefail' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must use 'set -euo pipefail' for safe execution"
fi

# ============================================================================
# Test 3: Script validates GARAGE_WEBUI_AUTH_USER env var is set
# ============================================================================
echo "      - checking script validates GARAGE_WEBUI_AUTH_USER is set"
if ! grep -Fq 'GARAGE_WEBUI_AUTH_USER' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must validate GARAGE_WEBUI_AUTH_USER is set"
fi

# ============================================================================
# Test 4: Script validates GARAGE_WEBUI_AUTH_PASSWORD env var is set
# ============================================================================
echo "      - checking script validates GARAGE_WEBUI_AUTH_PASSWORD is set"
if ! grep -Fq 'GARAGE_WEBUI_AUTH_PASSWORD' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must validate GARAGE_WEBUI_AUTH_PASSWORD is set"
fi

# ============================================================================
# Test 5: Script guards htpasswd availability
# ============================================================================
echo "      - checking script guards htpasswd availability"
if ! grep -Eq 'htpasswd|command -v htpasswd' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must check for 'htpasswd' availability"
fi

# ============================================================================
# Test 6: Script creates K8s Secret garage-webui-credentials
# ============================================================================
echo "      - checking script creates garage-webui-credentials secret"
if ! grep -Fq 'garage-webui-credentials' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must create K8s Secret 'garage-webui-credentials'"
fi

# ============================================================================
# Test 7: Secret includes key 'auth-user-pass'
# ============================================================================
echo "      - checking secret includes key 'auth-user-pass'"
if ! grep -Eq -- '--from-literal=auth-user-pass=' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must create secret with '--from-literal=auth-user-pass=...'"
fi

# ============================================================================
# Test 8: Uses --dry-run=client -o yaml | kubectl apply pattern
# ============================================================================
echo "      - checking script uses --dry-run=client -o yaml | kubectl apply pattern"
if ! grep -Eq -- '--dry-run=client -o yaml \| kubectl' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must use '--dry-run=client -o yaml | kubectl apply -f -' pattern for idempotent secret creation"
fi

# ============================================================================
# Test 9: Uses --kubeconfig ".kube/config"
# ============================================================================
echo "      - checking script uses --kubeconfig \".kube/config\""
if ! grep -Fq -- '--kubeconfig ".kube/config"' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must use '--kubeconfig \".kube/config\"' for consistent kubeconfig path"
fi

# ============================================================================
# Test 10: Uses KOSMOS_NAMESPACE with default kosmos
# ============================================================================
echo "      - checking script uses KOSMOS_NAMESPACE with default 'kosmos'"
if ! grep -Eq 'KOSMOS_NAMESPACE.*:-.*kosmos' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must use KOSMOS_NAMESPACE with default 'kosmos'"
fi

# ============================================================================
# Test 11: Script generates bcrypt htpasswd string
# ============================================================================
echo "      - checking script generates bcrypt htpasswd string (htpasswd -nbBC or similar bcrypt flag)"
if ! grep -Eq 'htpasswd -n[^ ]*B[^ ]*C|htpasswd -[^ ]*B' "$SET_SECRETS_SCRIPT"; then
  fail "Garage-webui set-secrets script must generate a bcrypt htpasswd string (e.g., htpasswd -nbBC ...)"
fi

# ============================================================================
# Test 12: .env.dist contains GARAGE_WEBUI_AUTH_USER=admin
# ============================================================================
echo "      - checking .env.dist contains GARAGE_WEBUI_AUTH_USER=admin"
if [ ! -f "$ENV_TEMPLATE_FILE" ]; then
  fail "Missing env template file: $ENV_TEMPLATE_FILE"
fi

if ! grep -Fq 'GARAGE_WEBUI_AUTH_USER=admin' "$ENV_TEMPLATE_FILE"; then
  fail ".env.dist must contain GARAGE_WEBUI_AUTH_USER=admin"
fi

# ============================================================================
# Test 13: .env.dist contains GARAGE_WEBUI_AUTH_PASSWORD=CHANGE_ME_GARAGE_WEBUI_AUTH_PASSWORD
# ============================================================================
echo "      - checking .env.dist contains GARAGE_WEBUI_AUTH_PASSWORD=CHANGE_ME_GARAGE_WEBUI_AUTH_PASSWORD"
if ! grep -Fq 'GARAGE_WEBUI_AUTH_PASSWORD=CHANGE_ME_GARAGE_WEBUI_AUTH_PASSWORD' "$ENV_TEMPLATE_FILE"; then
  fail ".env.dist must contain GARAGE_WEBUI_AUTH_PASSWORD=CHANGE_ME_GARAGE_WEBUI_AUTH_PASSWORD"
fi

# ============================================================================
# Test 14: Garage Web UI env vars are in alphabetical order
#          AUTH_PASSWORD before AUTH_USER
# ============================================================================
echo "      - checking Garage Web UI env vars are in alphabetical order within their block"
auth_password_line="$(grep -n '^GARAGE_WEBUI_AUTH_PASSWORD=' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"
auth_user_line="$(grep -n '^GARAGE_WEBUI_AUTH_USER=' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"

if [ -z "$auth_password_line" ] || [ -z "$auth_user_line" ]; then
  fail ".env.dist must contain both GARAGE_WEBUI_AUTH_PASSWORD and GARAGE_WEBUI_AUTH_USER"
fi

if [ "$auth_password_line" -ge "$auth_user_line" ]; then
  fail ".env.dist Garage Web UI vars must be alphabetically ordered: GARAGE_WEBUI_AUTH_PASSWORD (line $auth_password_line) must appear before GARAGE_WEBUI_AUTH_USER (line $auth_user_line)"
fi

# ============================================================================
# Test 15: Blank line separator before and after Garage Web UI block in .env.dist
# ============================================================================
echo "      - checking blank line separator before and after Garage Web UI block in .env.dist"
first_garage_webui_line="$(grep -n '^GARAGE_WEBUI_' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"
last_garage_webui_line="$(grep -n '^GARAGE_WEBUI_' "$ENV_TEMPLATE_FILE" | tail -1 | cut -d: -f1 || true)"

if [ -z "$first_garage_webui_line" ] || [ -z "$last_garage_webui_line" ]; then
  fail ".env.dist must contain GARAGE_WEBUI_ prefixed variables"
fi

# Check that the line before the first GARAGE_WEBUI_ variable is blank (separator from previous block)
line_before_garage_webui=$((first_garage_webui_line - 1))
if [ "$line_before_garage_webui" -gt 0 ]; then
  line_content="$(sed -n "${line_before_garage_webui}p" "$ENV_TEMPLATE_FILE")"
  if [ -n "$line_content" ]; then
    fail ".env.dist must have a blank line before the Garage Web UI block (line $line_before_garage_webui is not blank: '$line_content')"
  fi
fi

# Check that the line after the last GARAGE_WEBUI_ variable is blank (separator to next block),
# unless it is the end of the file
total_lines="$(wc -l < "$ENV_TEMPLATE_FILE")"
line_after_garage_webui=$((last_garage_webui_line + 1))
if [ "$line_after_garage_webui" -le "$total_lines" ]; then
  line_content="$(sed -n "${line_after_garage_webui}p" "$ENV_TEMPLATE_FILE")"
  if [ -n "$line_content" ]; then
    fail ".env.dist must have a blank line after the Garage Web UI block (line $line_after_garage_webui is not blank: '$line_content')"
  fi
fi

# ============================================================================
# Test 16: show-credentials.sh contains garage-webui-credentials secret token
# ============================================================================
echo "      - checking show-credentials.sh contains garage-webui-credentials secret token"
if [ ! -f "$SHOW_CREDENTIALS_SCRIPT" ]; then
  fail "Missing show-credentials.sh script: $SHOW_CREDENTIALS_SCRIPT"
fi

if ! grep -Fq 'garage-webui-credentials' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference secret 'garage-webui-credentials' for secret-first lookup"
fi

# ============================================================================
# Test 17: show-credentials.sh contains GARAGE_WEBUI_AUTH_USER env fallback
# ============================================================================
echo "      - checking show-credentials.sh contains GARAGE_WEBUI_AUTH_USER env fallback"
if ! grep -Fq 'GARAGE_WEBUI_AUTH_USER' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference GARAGE_WEBUI_AUTH_USER as env fallback"
fi

# ============================================================================
# Test 18: show-credentials.sh contains GARAGE_WEBUI_AUTH_PASSWORD env fallback
# ============================================================================
echo "      - checking show-credentials.sh contains GARAGE_WEBUI_AUTH_PASSWORD env fallback"
if ! grep -Fq 'GARAGE_WEBUI_AUTH_PASSWORD' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference GARAGE_WEBUI_AUTH_PASSWORD as env fallback"
fi

# ============================================================================
# Test 19: show-credentials.sh contains Garage UI row label
# ============================================================================
echo "      - checking show-credentials.sh contains Garage UI row label"
if ! grep -Fq 'Garage UI' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must include a 'Garage UI' row label in the credentials table"
fi

echo "    - garage-webui set-secrets script, env template, and credentials reporting are valid"
