#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WORDPRESS AUTHENTIK DASHBOARD LINK TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating Authentik dashboard link in WordPress account menu"

seed_file="src/apps/wordpress/bootstrap/seed-wordpress.php"
if [ ! -f "$seed_file" ]; then
  fail "WordPress seed file does not exist at $seed_file"
fi

seed_content=$(cat "$seed_file")

# Test 1: The #kosmos-dashboard# marker is present in the menu creation section
echo "      - checking #kosmos-dashboard# marker exists in menu creation"
if ! grep -q "#kosmos-dashboard#" <<< "$seed_content"; then
  fail "Missing #kosmos-dashboard# marker in seed file — expected addCustomItem call with this marker"
fi

# Test 2: The wp_nav_menu_objects filter handles the #kosmos-dashboard# marker
echo "      - checking wp_nav_menu_objects filter handles #kosmos-dashboard#"
filter_section=$(grep -A 60 "add_filter.*wp_nav_menu_objects" <<< "$seed_content" || true)
if [ -z "$filter_section" ]; then
  fail "Missing wp_nav_menu_objects filter registration in seed file"
fi
if ! grep -q "#kosmos-dashboard#" <<< "$filter_section"; then
  fail "wp_nav_menu_objects filter does not handle #kosmos-dashboard# marker"
fi

# Test 3: The dashboard URL is derived from OIDC_ISSUER, not hardcoded as authentik.kosmos.local
echo "      - checking dashboard URL is derived from OIDC_ISSUER (not hardcoded)"
# Extract the handler section for #kosmos-dashboard#
dashboard_handler=$(grep -A 10 "#kosmos-dashboard#" <<< "$seed_content" || true)
if [ -z "$dashboard_handler" ]; then
  fail "Could not extract #kosmos-dashboard# handler section from filter"
fi
if ! grep -q "OIDC_ISSUER" <<< "$dashboard_handler"; then
  fail "Dashboard URL must be derived from OIDC_ISSUER constant, not hardcoded. Expected OIDC_ISSUER near #kosmos-dashboard# handler."
fi
# Guard: ensure the host 'authentik.kosmos.local' is NOT hardcoded adjacent to the dashboard handler
if grep -q "authentik\.kosmos\.local" <<< "$dashboard_handler"; then
  fail "Dashboard URL must NOT hardcode 'authentik.kosmos.local' — it must be derived from OIDC_ISSUER"
fi

# Test 4: The dashboard item is hidden when the user is logged out
# The pattern is: check !is_user_logged_in() then `continue` (same as #loginpress-username#)
echo "      - checking dashboard item is hidden when logged out (is_user_logged_in guard with continue)"
# Grab a wider context window around the #kosmos-dashboard# handler to catch the guard
dashboard_block=$(grep -A 15 "#kosmos-dashboard#" <<< "$seed_content" || true)
if ! grep -q "is_user_logged_in" <<< "$dashboard_block"; then
  fail "Missing is_user_logged_in() guard in #kosmos-dashboard# handler — item must be hidden when logged out"
fi
if ! grep -q "continue" <<< "$dashboard_block"; then
  fail "Missing 'continue' statement in #kosmos-dashboard# handler — item must be skipped (removed from filtered array) when logged out"
fi

# Test 5: The dashboard item title is set to "Dashboard" when logged in
echo "      - checking dashboard item title is set to 'Dashboard' when logged in"
if ! grep -q "'Dashboard'" <<< "$dashboard_block" && ! grep -q '"Dashboard"' <<< "$dashboard_block"; then
  fail "Missing title assignment to 'Dashboard' in #kosmos-dashboard# handler"
fi

# Test 6: The /if/user/ path is referenced in the dashboard URL construction
echo "      - checking /if/user/ path is used in dashboard URL construction"
if ! grep -q "/if/user/" <<< "$dashboard_block"; then
  fail "Dashboard URL must include /if/user/ path (Authentik user dashboard path)"
fi

echo "    - Authentik dashboard link validation passed"
