#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GRAFANA SET-SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating grafana set-secrets script, env template, and credentials reporting"

SET_SECRETS_SCRIPT="src/apps/grafana/scripts/set-secrets.sh"
ENV_TEMPLATE_FILE=".env.dist"
SHOW_CREDENTIALS_SCRIPT="src/scripts/show-credentials.sh"

# ============================================================================
# Test 1: set-secrets.sh exists and is executable
# ============================================================================
echo "      - checking set-secrets.sh exists and is executable"
if [ ! -f "$SET_SECRETS_SCRIPT" ]; then
  fail "Missing grafana set-secrets script: $SET_SECRETS_SCRIPT"
fi

if [ ! -x "$SET_SECRETS_SCRIPT" ]; then
  fail "Grafana set-secrets script is not executable: $SET_SECRETS_SCRIPT"
fi

# ============================================================================
# Test 2: Script uses set -euo pipefail
# ============================================================================
echo "      - checking script uses set -euo pipefail"
if ! grep -Fq 'set -euo pipefail' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must use 'set -euo pipefail' for safe execution"
fi

# ============================================================================
# Test 3: Script validates GRAFANA_ADMIN_USER and GRAFANA_ADMIN_PASSWORD
# ============================================================================
echo "      - checking script validates GRAFANA_ADMIN_USER is set"
if ! grep -Fq 'GRAFANA_ADMIN_USER' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must validate GRAFANA_ADMIN_USER is set"
fi

echo "      - checking script validates GRAFANA_ADMIN_PASSWORD is set"
if ! grep -Fq 'GRAFANA_ADMIN_PASSWORD' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must validate GRAFANA_ADMIN_PASSWORD is set"
fi

# ============================================================================
# Test 4: Script creates K8s Secret grafana-admin-credentials
# ============================================================================
echo "      - checking script creates grafana-admin-credentials secret"
if ! grep -Fq 'grafana-admin-credentials' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must create K8s Secret 'grafana-admin-credentials'"
fi

# ============================================================================
# Test 5: Secret includes keys 'username' and 'password'
# ============================================================================
echo "      - checking secret includes key 'username'"
if ! grep -Eq -- '--from-literal=username=' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must create secret with '--from-literal=username=...'"
fi

echo "      - checking secret includes key 'password'"
if ! grep -Eq -- '--from-literal=password=' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must create secret with '--from-literal=password=...'"
fi

# ============================================================================
# Test 6: Uses --dry-run=client -o yaml | kubectl pattern
# ============================================================================
echo "      - checking script uses --dry-run=client -o yaml | kubectl apply pattern"
if ! grep -Eq -- '--dry-run=client -o yaml \| kubectl' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must use '--dry-run=client -o yaml | kubectl apply -f -' pattern for idempotent secret creation"
fi

# ============================================================================
# Test 7: Uses --kubeconfig ".kube/config"
# ============================================================================
echo "      - checking script uses --kubeconfig \".kube/config\""
if ! grep -Fq -- '--kubeconfig ".kube/config"' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must use '--kubeconfig \".kube/config\"' for consistent kubeconfig path"
fi

# ============================================================================
# Test 8: Uses KOSMOS_NAMESPACE with default kosmos
# ============================================================================
echo "      - checking script uses KOSMOS_NAMESPACE with default 'kosmos'"
if ! grep -Eq 'KOSMOS_NAMESPACE.*:-.*kosmos' "$SET_SECRETS_SCRIPT"; then
  fail "Grafana set-secrets script must use KOSMOS_NAMESPACE with default 'kosmos'"
fi

# ============================================================================
# Test 9: .env.dist contains GRAFANA_ADMIN_PASSWORD
# ============================================================================
echo "      - checking .env.dist contains GRAFANA_ADMIN_PASSWORD"
if [ ! -f "$ENV_TEMPLATE_FILE" ]; then
  fail "Missing env template file: $ENV_TEMPLATE_FILE"
fi

if ! grep -Eq '^GRAFANA_ADMIN_PASSWORD=' "$ENV_TEMPLATE_FILE"; then
  fail ".env.dist must contain GRAFANA_ADMIN_PASSWORD"
fi

# ============================================================================
# Test 10: .env.dist contains GRAFANA_ADMIN_USER
# ============================================================================
echo "      - checking .env.dist contains GRAFANA_ADMIN_USER"
if ! grep -Eq '^GRAFANA_ADMIN_USER=' "$ENV_TEMPLATE_FILE"; then
  fail ".env.dist must contain GRAFANA_ADMIN_USER"
fi

# ============================================================================
# Test 11: Grafana env vars are alphabetically ordered within their block
#          GRAFANA_ADMIN_PASSWORD must appear before GRAFANA_ADMIN_USER
# ============================================================================
echo "      - checking Grafana env vars are in alphabetical order within their block"
password_line="$(grep -n '^GRAFANA_ADMIN_PASSWORD=' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"
user_line="$(grep -n '^GRAFANA_ADMIN_USER=' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"

if [ -z "$password_line" ] || [ -z "$user_line" ]; then
  fail ".env.dist must contain both GRAFANA_ADMIN_PASSWORD and GRAFANA_ADMIN_USER"
fi

if [ "$password_line" -ge "$user_line" ]; then
  fail ".env.dist Grafana vars must be alphabetically ordered: GRAFANA_ADMIN_PASSWORD (line $password_line) must appear before GRAFANA_ADMIN_USER (line $user_line)"
fi

# ============================================================================
# Test 12: Blank line separator between adjacent app blocks
#          The Grafana block must be preceded or followed by a blank line
# ============================================================================
echo "      - checking blank line separator between Grafana block and adjacent app blocks"
first_grafana_line="$(grep -n '^GRAFANA_' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"
last_grafana_line="$(grep -n '^GRAFANA_' "$ENV_TEMPLATE_FILE" | tail -1 | cut -d: -f1 || true)"

if [ -z "$first_grafana_line" ] || [ -z "$last_grafana_line" ]; then
  fail ".env.dist must contain GRAFANA_ prefixed variables"
fi

# Check that the line before the first GRAFANA_ variable is blank (separator from previous block)
line_before_grafana=$((first_grafana_line - 1))
if [ "$line_before_grafana" -gt 0 ]; then
  line_content="$(sed -n "${line_before_grafana}p" "$ENV_TEMPLATE_FILE")"
  if [ -n "$line_content" ]; then
    fail ".env.dist must have a blank line before the Grafana block (line $line_before_grafana is not blank: '$line_content')"
  fi
fi

# Check that the line after the last GRAFANA_ variable is blank (separator to next block),
# unless it is the end of the file
total_lines="$(wc -l < "$ENV_TEMPLATE_FILE")"
line_after_grafana=$((last_grafana_line + 1))
if [ "$line_after_grafana" -le "$total_lines" ]; then
  line_content="$(sed -n "${line_after_grafana}p" "$ENV_TEMPLATE_FILE")"
  if [ -n "$line_content" ]; then
    fail ".env.dist must have a blank line after the Grafana block (line $line_after_grafana is not blank: '$line_content')"
  fi
fi

# ============================================================================
# Test 13: show-credentials.sh contains grafana-admin-credentials secret token
# ============================================================================
echo "      - checking show-credentials.sh contains grafana-admin-credentials secret token"
if [ ! -f "$SHOW_CREDENTIALS_SCRIPT" ]; then
  fail "Missing show-credentials.sh script: $SHOW_CREDENTIALS_SCRIPT"
fi

if ! grep -Fq 'grafana-admin-credentials' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference secret 'grafana-admin-credentials' for secret-first lookup"
fi

# ============================================================================
# Test 14: show-credentials.sh contains GRAFANA_ADMIN_USER env fallback
# ============================================================================
echo "      - checking show-credentials.sh contains GRAFANA_ADMIN_USER env fallback"
if ! grep -Fq 'GRAFANA_ADMIN_USER' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference GRAFANA_ADMIN_USER as env fallback"
fi

# ============================================================================
# Test 15: show-credentials.sh contains GRAFANA_ADMIN_PASSWORD env fallback
# ============================================================================
echo "      - checking show-credentials.sh contains GRAFANA_ADMIN_PASSWORD env fallback"
if ! grep -Fq 'GRAFANA_ADMIN_PASSWORD' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference GRAFANA_ADMIN_PASSWORD as env fallback"
fi

# ============================================================================
# Test 16: show-credentials.sh contains Grafana row label
# ============================================================================
echo "      - checking show-credentials.sh contains Grafana row label"
if ! grep -Fq 'Grafana' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must include a 'Grafana' row label in the credentials table"
fi

# ============================================================================
# Test 17: show-credentials.sh contains grafana.kosmos.local in Service URLs section
# ============================================================================
echo "      - checking show-credentials.sh contains grafana.kosmos.local in Service URLs section"
if ! grep -Fq 'grafana.kosmos.local' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh Service URLs section must include 'grafana.kosmos.local'"
fi

echo "    - grafana set-secrets script, env template, and credentials reporting are valid"
