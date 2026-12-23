#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE SET-SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage set-secrets script, env template, and credentials reporting"

SET_SECRETS_SCRIPT="src/apps/garage/scripts/set-secrets.sh"
ENV_TEMPLATE_FILE=".env.dist"
SHOW_CREDENTIALS_SCRIPT="src/scripts/show-credentials.sh"

# ============================================================================
# Test 1: set-secrets.sh exists and is executable
# ============================================================================
echo "      - checking set-secrets.sh exists and is executable"
if [ ! -f "$SET_SECRETS_SCRIPT" ]; then
  fail "Missing garage set-secrets script: $SET_SECRETS_SCRIPT"
fi

if [ ! -x "$SET_SECRETS_SCRIPT" ]; then
  fail "Garage set-secrets script is not executable: $SET_SECRETS_SCRIPT"
fi

# ============================================================================
# Test 2: Script uses set -euo pipefail
# ============================================================================
echo "      - checking script uses set -euo pipefail"
if ! grep -Fq 'set -euo pipefail' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must use 'set -euo pipefail' for safe execution"
fi

# ============================================================================
# Test 3: Script validates GARAGE_ADMIN_TOKEN env var is set
# ============================================================================
echo "      - checking script validates GARAGE_ADMIN_TOKEN is set"
if ! grep -Fq 'GARAGE_ADMIN_TOKEN' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must validate GARAGE_ADMIN_TOKEN is set"
fi

# ============================================================================
# Test 4: Script validates GARAGE_METRICS_TOKEN env var is set
# ============================================================================
echo "      - checking script validates GARAGE_METRICS_TOKEN is set"
if ! grep -Fq 'GARAGE_METRICS_TOKEN' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must validate GARAGE_METRICS_TOKEN is set"
fi

# ============================================================================
# Test 5: Script validates GARAGE_RPC_SECRET env var is set
# ============================================================================
echo "      - checking script validates GARAGE_RPC_SECRET is set"
if ! grep -Fq 'GARAGE_RPC_SECRET' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must validate GARAGE_RPC_SECRET is set"
fi

# ============================================================================
# Test 6: Script creates K8s Secret garage-credentials
# ============================================================================
echo "      - checking script creates garage-credentials secret"
if ! grep -Fq 'garage-credentials' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must create K8s Secret 'garage-credentials'"
fi

# ============================================================================
# Test 7: Secret includes key 'admin-token'
# ============================================================================
echo "      - checking secret includes key 'admin-token'"
if ! grep -Eq -- '--from-literal=admin-token=' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must create secret with '--from-literal=admin-token=...'"
fi

# ============================================================================
# Test 8: Secret includes key 'metrics-token'
# ============================================================================
echo "      - checking secret includes key 'metrics-token'"
if ! grep -Eq -- '--from-literal=metrics-token=' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must create secret with '--from-literal=metrics-token=...'"
fi

# ============================================================================
# Test 9: Secret includes key 'rpc-secret'
# ============================================================================
echo "      - checking secret includes key 'rpc-secret'"
if ! grep -Eq -- '--from-literal=rpc-secret=' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must create secret with '--from-literal=rpc-secret=...'"
fi

# ============================================================================
# Test 10: Uses --dry-run=client -o yaml | kubectl apply pattern
# ============================================================================
echo "      - checking script uses --dry-run=client -o yaml | kubectl apply pattern"
if ! grep -Eq -- '--dry-run=client -o yaml \| kubectl' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must use '--dry-run=client -o yaml | kubectl apply -f -' pattern for idempotent secret creation"
fi

# ============================================================================
# Test 11: Uses --kubeconfig ".kube/config"
# ============================================================================
echo "      - checking script uses --kubeconfig \".kube/config\""
if ! grep -Fq -- '--kubeconfig ".kube/config"' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must use '--kubeconfig \".kube/config\"' for consistent kubeconfig path"
fi

# ============================================================================
# Test 12: Uses TALOS_CLOUD_NAMESPACE with default talos-cloud
# ============================================================================
echo "      - checking script uses TALOS_CLOUD_NAMESPACE with default 'talos-cloud'"
if ! grep -Eq 'TALOS_CLOUD_NAMESPACE.*:-.*talos-cloud' "$SET_SECRETS_SCRIPT"; then
  fail "Garage set-secrets script must use TALOS_CLOUD_NAMESPACE with default 'talos-cloud'"
fi

# ============================================================================
# Test 13: .env.dist contains GARAGE_ADMIN_TOKEN=CHANGE_ME_GARAGE_ADMIN_TOKEN
# ============================================================================
echo "      - checking .env.dist contains GARAGE_ADMIN_TOKEN=CHANGE_ME_GARAGE_ADMIN_TOKEN"
if [ ! -f "$ENV_TEMPLATE_FILE" ]; then
  fail "Missing env template file: $ENV_TEMPLATE_FILE"
fi

if ! grep -Fq 'GARAGE_ADMIN_TOKEN=CHANGE_ME_GARAGE_ADMIN_TOKEN' "$ENV_TEMPLATE_FILE"; then
  fail ".env.dist must contain GARAGE_ADMIN_TOKEN=CHANGE_ME_GARAGE_ADMIN_TOKEN"
fi

# ============================================================================
# Test 14: .env.dist contains GARAGE_METRICS_TOKEN=CHANGE_ME_GARAGE_METRICS_TOKEN
# ============================================================================
echo "      - checking .env.dist contains GARAGE_METRICS_TOKEN=CHANGE_ME_GARAGE_METRICS_TOKEN"
if ! grep -Fq 'GARAGE_METRICS_TOKEN=CHANGE_ME_GARAGE_METRICS_TOKEN' "$ENV_TEMPLATE_FILE"; then
  fail ".env.dist must contain GARAGE_METRICS_TOKEN=CHANGE_ME_GARAGE_METRICS_TOKEN"
fi

# ============================================================================
# Test 15: .env.dist contains GARAGE_RPC_SECRET=CHANGE_ME_GARAGE_RPC_SECRET
# ============================================================================
echo "      - checking .env.dist contains GARAGE_RPC_SECRET=CHANGE_ME_GARAGE_RPC_SECRET"
if ! grep -Fq 'GARAGE_RPC_SECRET=CHANGE_ME_GARAGE_RPC_SECRET' "$ENV_TEMPLATE_FILE"; then
  fail ".env.dist must contain GARAGE_RPC_SECRET=CHANGE_ME_GARAGE_RPC_SECRET"
fi

# ============================================================================
# Test 16: Garage env vars are in alphabetical order
#          ADMIN_TOKEN before METRICS_TOKEN before RPC_SECRET
# ============================================================================
echo "      - checking Garage env vars are in alphabetical order within their block"
admin_token_line="$(grep -n '^GARAGE_ADMIN_TOKEN=' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"
metrics_token_line="$(grep -n '^GARAGE_METRICS_TOKEN=' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"
rpc_secret_line="$(grep -n '^GARAGE_RPC_SECRET=' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"

if [ -z "$admin_token_line" ] || [ -z "$metrics_token_line" ] || [ -z "$rpc_secret_line" ]; then
  fail ".env.dist must contain GARAGE_ADMIN_TOKEN, GARAGE_METRICS_TOKEN, and GARAGE_RPC_SECRET"
fi

if [ "$admin_token_line" -ge "$metrics_token_line" ]; then
  fail ".env.dist Garage vars must be alphabetically ordered: GARAGE_ADMIN_TOKEN (line $admin_token_line) must appear before GARAGE_METRICS_TOKEN (line $metrics_token_line)"
fi

if [ "$metrics_token_line" -ge "$rpc_secret_line" ]; then
  fail ".env.dist Garage vars must be alphabetically ordered: GARAGE_METRICS_TOKEN (line $metrics_token_line) must appear before GARAGE_RPC_SECRET (line $rpc_secret_line)"
fi

# ============================================================================
# Test 17: Blank line separator before and after Garage block in .env.dist
# ============================================================================
echo "      - checking blank line separator before and after Garage block in .env.dist"
first_garage_line="$(grep -n '^GARAGE_' "$ENV_TEMPLATE_FILE" | head -1 | cut -d: -f1 || true)"
last_garage_line="$(grep -n '^GARAGE_' "$ENV_TEMPLATE_FILE" | tail -1 | cut -d: -f1 || true)"

if [ -z "$first_garage_line" ] || [ -z "$last_garage_line" ]; then
  fail ".env.dist must contain GARAGE_ prefixed variables"
fi

# Check that the line before the first GARAGE_ variable is blank (separator from previous block)
line_before_garage=$((first_garage_line - 1))
if [ "$line_before_garage" -gt 0 ]; then
  line_content="$(sed -n "${line_before_garage}p" "$ENV_TEMPLATE_FILE")"
  if [ -n "$line_content" ]; then
    fail ".env.dist must have a blank line before the Garage block (line $line_before_garage is not blank: '$line_content')"
  fi
fi

# Check that the line after the last GARAGE_ variable is blank (separator to next block),
# unless it is the end of the file
total_lines="$(wc -l < "$ENV_TEMPLATE_FILE")"
line_after_garage=$((last_garage_line + 1))
if [ "$line_after_garage" -le "$total_lines" ]; then
  line_content="$(sed -n "${line_after_garage}p" "$ENV_TEMPLATE_FILE")"
  if [ -n "$line_content" ]; then
    fail ".env.dist must have a blank line after the Garage block (line $line_after_garage is not blank: '$line_content')"
  fi
fi

# ============================================================================
# Test 18: show-credentials.sh contains garage-credentials secret token
# ============================================================================
echo "      - checking show-credentials.sh contains garage-credentials secret token"
if [ ! -f "$SHOW_CREDENTIALS_SCRIPT" ]; then
  fail "Missing show-credentials.sh script: $SHOW_CREDENTIALS_SCRIPT"
fi

if ! grep -Fq 'garage-credentials' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference secret 'garage-credentials' for secret-first lookup"
fi

# ============================================================================
# Test 19: show-credentials.sh contains GARAGE_ADMIN_TOKEN env fallback
# ============================================================================
echo "      - checking show-credentials.sh contains GARAGE_ADMIN_TOKEN env fallback"
if ! grep -Fq 'GARAGE_ADMIN_TOKEN' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must reference GARAGE_ADMIN_TOKEN as env fallback"
fi

# ============================================================================
# Test 20: show-credentials.sh contains Garage row label
# ============================================================================
echo "      - checking show-credentials.sh contains Garage row label"
if ! grep -Fq 'Garage' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh must include a 'Garage' row label in the credentials table"
fi

# ============================================================================
# Test 21: show-credentials.sh contains garage.talos-cloud.local in Service URLs section
# ============================================================================
echo "      - checking show-credentials.sh contains garage.talos-cloud.local in Service URLs section"
if ! grep -Fq 'garage.talos-cloud.local' "$SHOW_CREDENTIALS_SCRIPT"; then
  fail "show-credentials.sh Service URLs section must include 'garage.talos-cloud.local'"
fi

echo "    - garage set-secrets script, env template, and credentials reporting are valid"
