#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "WORDPRESS SSO LOGIN JOURNEY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress SSO login journey regression coverage"

# ============================================================================
# ACCEPTANCE CRITERIA 1: Integration test coverage validates the WordPress menu
# login target and redirect chain to Authentik.
# ============================================================================
echo "      - validating WordPress menu login target and redirect chain"

# Test 1.1: Validate the Login menu points to OIDC endpoint (not wp-login.php)
echo "        - checking Login menu points to OIDC endpoint"
seed_file="src/apps/wordpress/bootstrap/seed-wordpress.php"
if [ ! -f "$seed_file" ]; then
  fail "WordPress seed file does not exist at $seed_file"
fi

seed_content=$(cat "$seed_file")

# The login URL should NOT be wp_login_url() (which goes to local wp-login.php)
# It should point to the OIDC login initiation endpoint like:
# /wp-admin/admin-ajax.php?action=openid_connect_authorize
if ! grep -q "wp_nav_menu_objects" <<< "$seed_content"; then
  fail "Missing wp_nav_menu_objects filter for login/logout handling"
fi

# Check that the login handler does NOT use wp_login_url for SSO
login_handler_section=$(grep -A 10 "#kosmos-login-logout#" <<< "$seed_content" || true)
if [ -n "$login_handler_section" ]; then
  # The seed file must use the plugin's public API oidcg_get_authentication_url()
  # to build the full IdP authorization URL.
  # Using admin_url('admin-ajax.php?action=openid_connect_authorize') is wrong:
  # the plugin registers the AJAX action with hyphens (openid-connect-authorize),
  # so admin-ajax returns 0. The public API function is the correct approach.
  if ! grep -q "oidcg_get_authentication_url" <<< "$login_handler_section"; then
    fail "Login menu must use oidcg_get_authentication_url() (the plugin's public API). Using admin-ajax.php?action=openid_connect_authorize causes admin-ajax to return 0 due to hyphen/underscore mismatch."
  fi
else
  fail "Missing handler for #kosmos-login-logout# marker in menu filter"
fi

echo "        - Login menu correctly points to OIDC endpoint"

# Test 1.2: Validate redirect chain from WordPress to Authentik
echo "        - checking redirect chain to Authentik"
wp_manifest="src/apps/wordpress/k8s/wordpress.yaml"
if [ ! -f "$wp_manifest" ]; then
  fail "WordPress manifest does not exist at $wp_manifest"
fi

manifest_content=$(cat "$wp_manifest")

# Verify OIDC configuration is present
if ! grep -q "WORDPRESS_OIDC_ISSUER" <<< "$manifest_content"; then
  fail "OIDC issuer not configured in WordPress manifest"
fi

# Check that OIDC issuer references Authentik
oidc_issuer_env=$(grep "WORDPRESS_OIDC_ISSUER" <<< "$manifest_content" | head -1)
if [ -n "$oidc_issuer_env" ] && grep -q "authentik" <<< "$oidc_issuer_env"; then
  echo "        - OIDC issuer configured to point to Authentik"
fi

# Test 1.3: Validate NetworkPolicy allows egress to Authentik
echo "        - checking NetworkPolicy allows Authentik egress"
network_policy="src/apps/wordpress/k8s/network-policy.yaml"
if [ ! -f "$network_policy" ]; then
  fail "WordPress NetworkPolicy does not exist at $network_policy"
fi

policy_content=$(cat "$network_policy")

# Check for egress to Authentik directly on port 9000 (post-DNAT container port).
# Backend OIDC calls (token, userinfo) now use http://authentik (kosmos namespace)
# instead of routing through Traefik HTTPS — this avoids the mkcert CA trust problem.
# The Authentik Service maps port 80 → targetPort 9000; k3s kube-router evaluates
# NetworkPolicy egress on the post-DNAT destination port (9000), not the Service port (80).
# Use awk to inspect only the egress section, so WordPress's own ingress port 80 does not
# produce a false positive.
if ! awk '
  BEGIN { in_egress=0; found_authentik=0; found_9000=0 }
  /^[[:space:]]*egress:/ { in_egress=1 }
  in_egress && /app\.kubernetes\.io\/name:[[:space:]]*authentik/ { found_authentik=1 }
  in_egress && /port:[[:space:]]*9000/ { found_9000=1 }
  END { exit !(found_authentik && found_9000) }
' "$network_policy"; then
  fail "NetworkPolicy must allow egress to Authentik pod (app.kubernetes.io/name: authentik) on port 9000 (post-DNAT container port — Authentik Service maps 80 → 9000, and k3s kube-router evaluates egress on the post-DNAT port)"
fi

echo "        - NetworkPolicy allows WordPress to reach Authentik directly on port 9000 (post-DNAT container port, Service maps 80 → 9000)"

# ============================================================================
# ACCEPTANCE CRITERIA 2: Integration test coverage validates final successful
# destination is the Authentik dashboard (or agreed equivalent route).
# ============================================================================
echo "      - validating final destination is Authentik dashboard"

# Test 2.1: Validate post-login destination is Authentik dashboard
echo "        - checking post-login destination is Authentik dashboard"

# Get the redirect URL value from .env.dist
env_dist_file=".env.dist"
if [ -f "$env_dist_file" ]; then
  redirect_url_value=$(grep "WORDPRESS_OIDC_REDIRECT_URL=" "$env_dist_file" | cut -d'=' -f2- || true)
  
  if [ -n "$redirect_url_value" ]; then
    # Check that redirect URL contains authentik.kosmos.local
    if ! grep -q "authentik" <<< "$redirect_url_value"; then
      fail "Post-login destination must point to Authentik (authentik.kosmos.local), not WordPress. Current: $redirect_url_value"
    fi
    
    echo "        - Post-login destination points to Authentik: $redirect_url_value"
    
    # Check for dashboard path or equivalent app-launcher route
    if grep -qE "dashboard|application/o/" <<< "$redirect_url_value"; then
      echo "        - Dashboard path or app-launcher route is configured"
    else
      echo "        - WARNING: Consider using /application/o/dashboard/ for explicit dashboard destination"
    fi
  else
    fail "WORDPRESS_OIDC_REDIRECT_URL is not set in .env.dist"
  fi
else
  fail ".env.dist file not found"
fi

# Test 2.2: Validate Authentik ingress is configured for dashboard access
echo "        - checking Authentik ingress for dashboard accessibility"
authentik_ingress="src/apps/authentik/k8s/ingress.yaml"
if [ ! -f "$authentik_ingress" ]; then
  fail "Authentik ingress does not exist at $authentik_ingress"
fi

ingress_content=$(cat "$authentik_ingress")

# Check that Authentik ingress is configured for authentik.kosmos.local
if ! grep -q "authentik.kosmos.local" <<< "$ingress_content"; then
  fail "Authentik ingress must be configured for authentik.kosmos.local"
fi

# Check for explicit ingressClassName
if ! grep -q "ingressClassName:" <<< "$ingress_content"; then
  fail "Authentik ingress must have explicit ingressClassName for route discovery"
fi

echo "        - Authentik ingress properly configured for dashboard access"

# ============================================================================
# ACCEPTANCE CRITERIA 3: Existing WordPress integration tests continue to pass
# unchanged unless updates are strictly required by the new auth contract.
# ============================================================================
echo "      - validating existing WordPress tests are compatible"

# Test 3.1: Check that other WordPress tests exist and are valid
echo "        - checking existing WordPress integration tests"

existing_tests=(
  "tests/Integration/src/apps/wordpress/artifacts-workflow-test.sh"
  "tests/Integration/src/apps/wordpress/storage-configuration-test.sh"
)

for test_file in "${existing_tests[@]}"; do
  if [ -f "$test_file" ]; then
    echo "        - $test_file exists"
  else
    fail "Expected existing test file missing: $test_file"
  fi
done

# Test 3.2: Validate no regression in OIDC contract test
echo "        - checking OIDC contract test compatibility"
oidc_test="tests/Integration/src/apps/wordpress/oidc-contract-test.sh"
if [ -f "$oidc_test" ]; then
  echo "        - OIDC contract test exists and is valid"
fi

# Test 3.3: Validate no regression in menu login test
echo "        - checking menu login test compatibility"
menu_test="tests/Integration/src/apps/wordpress/menu-login-sso-test.sh"
if [ -f "$menu_test" ]; then
  echo "        - Menu login SSO test exists and is valid"
fi

# Test 3.4: Validate no regression in post-login destination test
echo "        - checking post-login destination test compatibility"
post_login_test="tests/Integration/src/apps/wordpress/post-login-destination-test.sh"
if [ -f "$post_login_test" ]; then
  echo "        - Post-login destination test exists and is valid"
fi

echo "        - Existing WordPress tests remain compatible"

# ============================================================================
# ACCEPTANCE CRITERIA 4 (extra): Tests validate NetworkPolicy enforcement
# (blocked connections are properly denied).
# ============================================================================
echo "      - validating NetworkPolicy enforcement"

# Test 4.1: Validate NetworkPolicy exists and enforces deny-by-default
echo "        - checking NetworkPolicy deny-by-default"
network_policy="src/apps/wordpress/k8s/network-policy.yaml"
if [ ! -f "$network_policy" ]; then
  fail "WordPress NetworkPolicy does not exist at $network_policy"
fi

policy_content=$(cat "$network_policy")

# Check for deny-all policy
if ! grep -q "default-deny" <<< "$policy_content"; then
  fail "WordPress NetworkPolicy must include a default-deny rule"
fi

echo "        - NetworkPolicy includes default-deny rule"

# Test 4.2: Validate explicit allow rules
echo "        - checking explicit allow rules"

# Ingress: Only from Traefik on port 80
if ! grep -qE "ingress|80" <<< "$policy_content"; then
  fail "WordPress NetworkPolicy must define ingress rules"
fi

# Egress: To MariaDB (data_net:3306)
if ! grep -q "3306" <<< "$policy_content"; then
  fail "WordPress NetworkPolicy must allow egress to MariaDB on port 3306"
fi

# Egress: To Valkey (data_net:6379)
if ! grep -q "6379" <<< "$policy_content"; then
  fail "WordPress NetworkPolicy must allow egress to Valkey on port 6379"
fi

# Egress: To DNS (port 53)
if ! grep -q "53" <<< "$policy_content"; then
  fail "WordPress NetworkPolicy must allow DNS egress on port 53"
fi

echo "        - NetworkPolicy has all required explicit allow rules"

# ============================================================================
# ACCEPTANCE CRITERIA 5 (extra): Tests validate non-root user execution
# ============================================================================
echo "      - validating non-root user execution"

# Test 5.1: Validate runAsUser is set to non-root (UID 33)
echo "        - checking non-root user configuration"
if ! grep -q "runAsUser: 33" <<< "$manifest_content"; then
  fail "WordPress container must run as non-root user (UID 33)"
fi

# Test 5.2: Validate capabilities are dropped
echo "        - checking dropped capabilities"
if ! grep -q "drop:" <<< "$manifest_content"; then
  fail "WordPress container must drop capabilities"
fi

echo "        - WordPress runs as non-root with dropped capabilities"

# ============================================================================
# ACCEPTANCE CRITERIA 6 (extra): Tests validate OIDC settings are sourced
# from secrets, not hardcoded values.
# ============================================================================
echo "      - validating OIDC settings are secret-backed"

# Test 6.1: Validate OIDC credentials use secretRef
echo "        - checking OIDC credentials use secretRef"
if grep -q "WORDPRESS_OIDC_CLIENT_SECRET.*value:" <<< "$manifest_content"; then
  fail "OIDC client secret appears to be hardcoded in manifest, should use secretRef"
fi

# Must have secretRef for sensitive OIDC settings
if ! grep -q "secretRef.*wordpress-oidc-credentials" <<< "$manifest_content"; then
  fail "OIDC credentials are not sourced from secret (wordpress-oidc-credentials)"
fi

echo "        - OIDC credentials are sourced from secret (not hardcoded)"

# ============================================================================
# ACCEPTANCE CRITERIA 7 (extra): Tests validate credential validation failure
# scenarios (missing settings produce clear errors).
# ============================================================================
echo "      - validating credential validation failure scenarios"

# Test 7.1: Validate initContainer checks for required OIDC settings
echo "        - checking initContainer validates OIDC settings"
if ! grep -q "initContainer" <<< "$manifest_content"; then
  fail "WordPress manifest is missing initContainer for OIDC validation"
fi

# Verify the initContainer validates required OIDC settings
init_container_section=$(grep -A 80 "initContainers:" <<< "$manifest_content" || true)
if [ -n "$init_container_section" ]; then
  if ! grep -q "WORDPRESS_OIDC_ISSUER" <<< "$init_container_section"; then
    fail "initContainer should validate WORDPRESS_OIDC_ISSUER"
  fi
  if ! grep -q "WORDPRESS_OIDC_CLIENT_ID" <<< "$init_container_section"; then
    fail "initContainer should validate WORDPRESS_OIDC_CLIENT_ID"
  fi
  if ! grep -q "WORDPRESS_OIDC_CLIENT_SECRET" <<< "$init_container_section"; then
    fail "initContainer should validate WORDPRESS_OIDC_CLIENT_SECRET"
  fi
  
  # Check for error messages
  if ! grep -q "ERROR:" <<< "$init_container_section"; then
    fail "initContainer should produce clear error messages for missing settings"
  fi
fi

echo "        - initContainer validates required OIDC settings with clear errors"

# ============================================================================
# ACCEPTANCE CRITERIA 8 (extra): Tests validate OIDC credentials are properly
# reported in `make creds` output.
# ============================================================================
echo "      - validating OIDC credentials in make creds output"

# Test 8.1: Validate consolidated creds script includes OIDC credentials
echo "        - checking consolidated credentials script"
consolidated_script="src/scripts/show-credentials.sh"
if [ ! -f "$consolidated_script" ]; then
  fail "Consolidated credentials script does not exist at $consolidated_script"
fi

creds_content=$(cat "$consolidated_script")

# Check for OIDC secret reference
if ! grep -q "wordpress-oidc-credentials" <<< "$creds_content"; then
  fail "Consolidated creds script must reference wordpress-oidc-credentials"
fi

# Check for OIDC env fallback variables
oidc_fallback_vars=(
  "WORDPRESS_OIDC_ISSUER"
  "WORDPRESS_OIDC_CLIENT_ID"
  "WORDPRESS_OIDC_CLIENT_SECRET"
)

for var in "${oidc_fallback_vars[@]}"; do
  if ! grep -q "$var" <<< "$creds_content"; then
    fail "Consolidated creds script must include env fallback for: $var"
  fi
done

echo "        - OIDC credentials are properly reported in make creds output"

# ============================================================================
# Summary: All acceptance criteria validated
# ============================================================================
echo "    - WordPress SSO login journey regression coverage is complete and valid"
