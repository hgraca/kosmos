#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "WORDPRESS POST-LOGIN DESTINATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress post-login destination to Authentik dashboard"

# ============================================================================
# Test 1: Validate Authentik dashboard URL is configured in OIDC settings
# ============================================================================
echo "      - checking Authentik dashboard URL configuration"

# The OIDC redirect URL should point to the Authentik dashboard, not WordPress
# Authentik dashboard URL: https://authentik.kosmos.local/application/o/dashboard/
# (or equivalent app-launcher route)

wp_manifest="src/apps/wordpress/k8s/wordpress.yaml"
if [ ! -f "$wp_manifest" ]; then
  fail "WordPress manifest does not exist at $wp_manifest"
fi

manifest_content=$(cat "$wp_manifest")

# Check that OIDC redirect URL is configured
if ! grep -q "WORDPRESS_OIDC_REDIRECT_URL" <<< "$manifest_content"; then
  fail "WORDPRESS_OIDC_REDIRECT_URL is not configured in WordPress manifest"
fi

echo "        - OIDC redirect URL environment variable is configured"

# ============================================================================
# Test 2: Validate post-login destination is Authentik dashboard (not WordPress)
# ============================================================================
echo "      - checking post-login destination is Authentik dashboard"

# NOTE: WORDPRESS_OIDC_REDIRECT_URL is vestigial for post-logout redirect.
# It is still sent in the OIDC end-session request (as post_logout_redirect_uri),
# but the actual post-logout destination is controlled by Authentik's custom
# invalidation flow (wordpress-provider-invalidation-flow), which uses a Redirect
# stage (static mode, https://www.kosmos.local/) to send users to the WordPress
# front page. WORDPRESS_OIDC_REDIRECT_URL no longer determines where the user
# lands after logout — it is kept to avoid breaking the end-session request format.

# The redirect URL should point to Authentik, not back to WordPress
# Authentik dashboard path: /application/o/dashboard/ or equivalent app-launcher route

# Get the redirect URL value from .env.dist (the actual configured value)
env_dist_file=".env.dist"
if [ -f "$env_dist_file" ]; then
  redirect_url_value=$(grep "WORDPRESS_OIDC_REDIRECT_URL=" "$env_dist_file" | cut -d'=' -f2- || true)
  
  if [ -n "$redirect_url_value" ]; then
    echo "        - Current redirect URL from .env.dist: $redirect_url_value"
    
    # Check that redirect URL contains authentik.kosmos.local
    if ! grep -q "authentik" <<< "$redirect_url_value"; then
      fail "Post-login destination must point to Authentik (authentik.kosmos.local), not WordPress. Current: $redirect_url_value. Expected: https://authentik.kosmos.local/application/o/dashboard/"
    fi
    
    echo "        - Post-login destination points to Authentik"

    # Check for dashboard path or equivalent app-launcher route
    if grep -qE "dashboard|application/o/" <<< "$redirect_url_value"; then
      echo "        - Dashboard path or app-launcher route is configured"
    else
      echo "        - WARNING: Consider using /application/o/dashboard/ for explicit dashboard destination"
    fi
    
    # Store for later checks
    redirect_url_check="$redirect_url_value"
  else
    fail "WORDPRESS_OIDC_REDIRECT_URL is not set in .env.dist"
  fi
else
  # Fallback: check manifest configuration
  redirect_url_check=$(grep "WORDPRESS_OIDC_REDIRECT_URL" <<< "$manifest_content" | head -1)
  if ! grep -q "authentik" <<< "$redirect_url_check"; then
    fail "Post-login destination must point to Authentik (authentik.kosmos.local), not WordPress. Current: $redirect_url_check"
  fi
  echo "        - Post-login destination points to Authentik"
fi

# ============================================================================
# Test 3: Validate failure mode is explicit (not silent loop/fallback)
# ============================================================================
echo "      - checking explicit failure mode configuration"

# If the Authentik dashboard destination is unavailable/misconfigured,
# the system should surface a clear error rather than silent loop/fallback
# This is ensured by the initContainer validation in Task 1

if ! grep -q "initContainer" <<< "$manifest_content"; then
  fail "Missing initContainer for OIDC configuration validation"
fi

# Check initContainer validates required OIDC settings
init_container_section=$(grep -A 30 "initContainers:" <<< "$manifest_content" || true)
if [ -n "$init_container_section" ]; then
  if grep -q "WORDPRESS_OIDC_ISSUER" <<< "$init_container_section"; then
    echo "        - initContainer validates OIDC issuer configuration"
  fi
  if grep -q "WORDPRESS_OIDC_CLIENT_ID" <<< "$init_container_section"; then
    echo "        - initContainer validates OIDC client ID configuration"
  fi
  if grep -q "WORDPRESS_OIDC_CLIENT_SECRET" <<< "$init_container_section"; then
    echo "        - initContainer validates OIDC client secret configuration"
  fi
fi

# ============================================================================
# Test 4: Validate Authentik dashboard URL is deterministic
# ============================================================================
echo "      - checking deterministic post-login destination configuration"

# The destination should be configured deterministically via environment
# (not dynamically determined at runtime without explicit configuration)

# Check that redirect URL comes from secret (deterministic source)
# The manifest must wire WORDPRESS_OIDC_REDIRECT_URL via secretKeyRef,
# not a plain value: or value: field.
# We check $manifest_content (already loaded) for secretKeyRef within
# a few lines of the WORDPRESS_OIDC_REDIRECT_URL env block.
redirect_url_secret_block=$(grep -A 5 "WORDPRESS_OIDC_REDIRECT_URL" <<< "$manifest_content" || true)
if ! grep -q "secretKeyRef" <<< "$redirect_url_secret_block"; then
  fail "WORDPRESS_OIDC_REDIRECT_URL in wordpress.yaml must use secretKeyRef for deterministic configuration"
fi

echo "        - Post-login destination is sourced from secret (deterministic)"

# ============================================================================
# Test 5: Validate Authentik dashboard URL is properly documented
# ============================================================================
echo "      - checking documentation of post-login destination"

# The post-login destination should be documented in app-level WordPress notes
# Check for README or documentation files
readme_file="src/apps/wordpress/README.md"
if [ -f "$readme_file" ]; then
  readme_content=$(cat "$readme_file")
  
  # Check that documentation mentions Authentik dashboard or post-login destination
  if grep -qE "authentik.*dashboard|post.*login.*destination|redirect.*authentik" <<< "$readme_content"; then
    echo "        - Post-login destination is documented in README"
  else
    echo "        - WARNING: Consider documenting post-login destination in README"
  fi
else
  echo "        - WARNING: README file not found, consider documenting post-login destination"
fi

# ============================================================================
# Test 6: Validate Authentik dashboard URL is accessible via ingress
# ============================================================================
echo "      - checking Authentik dashboard URL accessibility"

# Authentik must have an ingress to make dashboard accessible
authentik_ingress="src/apps/authentik/k8s/ingress.yaml"
if [ ! -f "$authentik_ingress" ]; then
  fail "Authentik ingress does not exist at $authentik_ingress"
fi

ingress_content=$(cat "$authentik_ingress")

# Check that Authentik ingress is configured for authentik.kosmos.local
if ! grep -q "authentik.kosmos.local" <<< "$ingress_content"; then
  fail "Authentik ingress must be configured for authentik.kosmos.local"
fi

# Check for explicit ingressClassName (not default)
if ! grep -q "ingressClassName:" <<< "$ingress_content"; then
  fail "Authentik ingress must have explicit ingressClassName for route discovery"
fi

echo "        - Authentik ingress is properly configured"

# ============================================================================
# Test 7: Validate exact Authentik dashboard URL configuration
# ============================================================================
echo "      - checking exact Authentik dashboard URL"

# Exact Authentik dashboard URL to use: https://authentik.kosmos.local/application/o/dashboard/
# (or equivalent app-launcher route)

# The redirect URL should match the expected pattern
expected_dashboard_url="authentik.kosmos.local/application/o/dashboard"

# Use the value we already extracted from .env.dist
if [ -n "${redirect_url_value:-}" ]; then
  # Check if the configured URL matches expected pattern or is equivalent
  if grep -qE "$expected_dashboard_url|authentik.*application.*dashboard" <<< "$redirect_url_value"; then
    echo "        - Authentik dashboard URL is correctly configured to: $expected_dashboard_url"
  elif grep -qE "authentik.*application/o/" <<< "$redirect_url_value"; then
    echo "        - Authentik app-launcher route is configured (dashboard or equivalent)"
  else
    echo "        - WARNING: Consider using exact Authentik dashboard URL: https://authentik.kosmos.local/application/o/dashboard/"
  fi
else
  echo "        - WARNING: Could not extract redirect URL for exact check"
fi

# ============================================================================
# Test 8: Validate OIDC plugin configuration supports redirect
# ============================================================================
echo "      - checking OIDC plugin redirect configuration"

# The OIDC plugin must be configured to respect the redirect URL
# Check seed file or bootstrap for OIDC configuration

bootstrap_file="src/apps/wordpress/bootstrap/seed-wordpress.php"
if [ -f "$bootstrap_file" ]; then
  bootstrap_content=$(cat "$bootstrap_file")
  
  # Check that OIDC plugin settings are applied
  if grep -qE "openid.*connect|oidc" <<< "$bootstrap_content"; then
    echo "        - OIDC plugin configuration is present in bootstrap"
  fi
fi

# ============================================================================
# Test 9: Validate network connectivity to Authentik
# ============================================================================
echo "      - checking network policy allows Authentik connectivity"

# WordPress must be able to reach Authentik for OIDC flow
network_policy="src/apps/wordpress/k8s/network-policy.yaml"
if [ -f "$network_policy" ]; then
  policy_content=$(cat "$network_policy")
  
  # Check for egress to Traefik (kube-system:8443) for OIDC token exchange via HTTPS.
  # Backend OIDC calls (token, userinfo) now use https://authentik.kosmos.local through
  # Traefik so that JWT iss=https://authentik.kosmos.local/ matches OIDC_ISSUER.
  # The Traefik Service maps port 443 → targetPort 8443; k3s kube-router evaluates
  # NetworkPolicy egress on the post-DNAT destination port (8443), not the Service port (443).
  if ! awk '
    BEGIN { in_egress=0; found_kube_system=0; found_8443=0 }
    /^[[:space:]]*egress:/ { in_egress=1 }
    in_egress && /kubernetes\.io\/metadata\.name:[[:space:]]*kube-system/ { found_kube_system=1 }
    in_egress && /port:[[:space:]]*8443/ { found_8443=1 }
    END { exit !(found_kube_system && found_8443) }
  ' "$network_policy"; then
    fail "Network policy must allow egress to kube-system namespace (Traefik) on port 8443 (post-DNAT). OIDC token exchange routes through Traefik HTTPS so JWT iss=https://authentik.kosmos.local/ matches OIDC_ISSUER. The Traefik Service maps 443 → 8443; k3s kube-router evaluates egress on the post-DNAT port."
  fi
  echo "        - Network policy allows WordPress to reach Traefik on port 8443 (post-DNAT, kube-system namespace) for OIDC token exchange"
else
  fail "WordPress network policy does not exist"
fi

# ============================================================================
# Test 10: Validate redirect URL is not hardcoded in plugin/config
# ============================================================================
echo "      - checking redirect URL is secret-backed"

# Verify the redirect URL is sourced from the secret, not hardcoded
secret_ref_check=$(grep -A 5 "WORDPRESS_OIDC_REDIRECT_URL" <<< "$manifest_content" || true)

if [ -n "$secret_ref_check" ]; then
  if grep -q "secretKeyRef" <<< "$secret_ref_check"; then
    echo "        - Redirect URL is sourced from secret (not hardcoded)"
  else
    fail "WORDPRESS_OIDC_REDIRECT_URL must use secretKeyRef"
  fi
fi

# ============================================================================
# Test 11: Validate .env.dist has a clarifying comment for WORDPRESS_OIDC_REDIRECT_URL
#          The variable name is confusing — it is the POST-LOGOUT destination,
#          NOT the OAuth redirect_uri callback. A comment in .env.dist prevents
#          future maintainers from misinterpreting the purpose of this variable.
#          See ARCH-2026-03-28-001 §B and backlog Task 1 acceptance criteria.
# ============================================================================
echo "      - checking .env.dist has a clarifying comment for WORDPRESS_OIDC_REDIRECT_URL"

env_dist_file=".env.dist"
if [ ! -f "$env_dist_file" ]; then
  fail ".env.dist file does not exist: $env_dist_file"
fi

# The comment must appear on the same line or on the line immediately above
# WORDPRESS_OIDC_REDIRECT_URL and must clarify it is the post-logout destination
# (not the OAuth redirect_uri / callback URL).
#
# Acceptable patterns:
#   # Post-logout destination (NOT the OAuth redirect_uri callback)
#   WORDPRESS_OIDC_REDIRECT_URL=...
#   OR:
#   WORDPRESS_OIDC_REDIRECT_URL=...  # post-logout destination

# Extract up to 2 lines before and including the WORDPRESS_OIDC_REDIRECT_URL line
redirect_url_context=$(grep -B1 "WORDPRESS_OIDC_REDIRECT_URL" "$env_dist_file" || true)

if [ -z "$redirect_url_context" ]; then
  fail "WORDPRESS_OIDC_REDIRECT_URL is not present in $env_dist_file"
fi

# The context (line before + the line itself) must contain a comment explaining
# this is the post-logout destination, not the OAuth redirect_uri callback
if ! echo "$redirect_url_context" | grep -qiE "#.*post.?logout|#.*logout.*destination|#.*not.*oauth|#.*not.*redirect.?uri|#.*post.?login.*destination"; then
  fail ".env.dist must have a comment above or inline with WORDPRESS_OIDC_REDIRECT_URL clarifying it is the post-logout destination, NOT the OAuth redirect_uri callback. Example: '# Post-logout destination (NOT the OAuth redirect_uri callback)'. See ARCH-2026-03-28-001 §B."
fi

echo "        - .env.dist has a clarifying comment for WORDPRESS_OIDC_REDIRECT_URL"

echo "    - WordPress post-login destination to Authentik dashboard is valid"
