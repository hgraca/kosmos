#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "WORDPRESS MENU LOGIN SSO TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress menu login SSO behavior"

# Test 1: Validate menu login filter implementation exists
echo "      - checking menu login filter implementation"
seed_file="src/apps/wordpress/bootstrap/seed-wordpress.php"
if [ ! -f "$seed_file" ]; then
  fail "WordPress seed file does not exist at $seed_file"
fi

seed_content=$(cat "$seed_file")

# Check that the wp_nav_menu_objects filter exists for login/logout handling
if ! grep -q "wp_nav_menu_objects" <<< "$seed_content"; then
  fail "Missing wp_nav_menu_objects filter for login/logout handling"
fi

# Test 2: Validate Login menu action points to OIDC endpoint (not wp-login.php)
echo "      - checking Login menu points to OIDC endpoint"
# The login URL should NOT be wp_login_url() (which goes to local wp-login.php)
# It should point to the OIDC login initiation endpoint like:
# /wp-admin/admin-ajax.php?action=openid_connect_authorize

# Extract the section handling the login/logout marker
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

# Test 3: Validate redirect to Authentik (not local wp-login.php)
echo "      - checking Authentik redirect configuration"
# The OIDC plugin should be configured to redirect to Authentik after login
# Check for OIDC redirect configuration in the manifest
wp_manifest="src/apps/wordpress/k8s/wordpress.yaml"
if [ ! -f "$wp_manifest" ]; then
  fail "WordPress manifest does not exist at $wp_manifest"
fi

manifest_content=$(cat "$wp_manifest")

# Check that OIDC settings reference Authentik
if grep -q "WORDPRESS_OIDC_ISSUER" <<< "$manifest_content"; then
  echo "        - OIDC issuer configuration present"
fi

# Test 4: Validate logged-in behavior (logout action still works)
echo "      - checking logout action implementation"
# The filter should handle logged-in users with logout URL
if ! grep -q "wp_logout_url" <<< "$seed_content"; then
  fail "Missing wp_logout_url handling for logged-in users"
fi

# Verify logout URL is properly set for logged-in state
if ! grep -q "is_user_logged_in()" <<< "$seed_content"; then
  fail "Missing is_user_logged_in() check for logout action"
fi

# Test 5: Validate URL encoding for external/user input in auth redirects
echo "      - checking URL encoding in auth redirects"
# URL parameters in auth redirects should be URL-encoded
# Look for rawurlencode or urlencode usage for redirect parameters
if ! grep -q "rawurlencode\|urlencode" <<< "$seed_content"; then
  # URL encoding is recommended for security when building redirect URLs
  # Check if redirect URLs properly handle user input
  if grep -q "kosmos_profile_url\|home_url" <<< "$seed_content"; then
    echo "        - WARNING: Consider adding rawurlencode() for redirect parameters"
  fi
fi

# Test 6: Validate logout works with SSO (should redirect to Authentik logout)
echo "      - checking SSO logout configuration"
# When using SSO, logout should also handle the SSO session
# Check if there's any Authentik logout handling
if ! grep -q "authentik.*logout\|logout.*authentik" <<< "$seed_content"; then
  echo "        - WARNING: Consider adding Authentik SSO logout handling"
fi

# Test 7: Validate OIDC plugin is properly installed and configured
echo "      - checking OIDC plugin configuration"
if ! grep -q "daggerhart-openid-connect-generic" <<< "$seed_content"; then
  fail "Missing OIDC plugin reference in seed file"
fi

# Test 8: Validate menu item uses SSO login marker
echo "      - checking SSO login marker in menu"
# The menu should use a marker that triggers SSO login instead of local form
if ! grep -q "#kosmos-login-logout#\|#loginpress-login-logout#" <<< "$seed_content"; then
  fail "Missing SSO login marker in menu items"
fi

# Test 9: Validate login redirect destination is Authentik (not WordPress)
echo "      - checking login redirect destination"
# After successful SSO login, should redirect to Authentik dashboard
# Check if there's redirect URL configuration for OIDC
if ! grep -q "WORDPRESS_OIDC_REDIRECT_URL" <<< "$manifest_content"; then
  echo "        - WARNING: WORDPRESS_OIDC_REDIRECT_URL not found in manifest"
fi

# Test 10: Validate the mu-plugin file that handles menu transformations
echo "      - checking mu-plugin for menu transformations"
mu_plugin_dir="/tmp"
if [ -d "$mu_plugin_dir" ]; then
  # The seed file creates the mu-plugin inline, verify the filter logic
  if ! grep -q "add_filter.*wp_nav_menu_objects" <<< "$seed_content"; then
    fail "Missing wp_nav_menu_objects filter registration"
  fi
fi

echo "    - WordPress menu login SSO behavior is valid"
