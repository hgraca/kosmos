#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "E2E INFRASTRUCTURE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating e2e infrastructure wiring"

PLAYWRIGHT_CONFIG="tests/e2e/playwright.config.js"
SPECS_DIR="tests/e2e/specs"
SPEC_FILE="tests/e2e/specs/wordpress-sso.spec.js"
MAKEFILE_PATH="Makefile"

# ============================================================================
# (1) Playwright config exists
# ============================================================================
echo "      - (1) checking Playwright config exists"

if [ ! -f "$PLAYWRIGHT_CONFIG" ]; then
  fail "Playwright config does not exist: $PLAYWRIGHT_CONFIG"
fi

config_content=$(cat "$PLAYWRIGHT_CONFIG")

# ============================================================================
# (2) Playwright config has baseURL set to https://kosmos.local
# ============================================================================
echo "      - (2) checking Playwright config has baseURL set to 'https://kosmos.local'"

if ! grep -q "https://kosmos.local" <<< "$config_content"; then
  fail "Playwright config must set baseURL to 'https://kosmos.local' (found: $(grep -o "baseURL.*" <<< "$config_content" || echo 'nothing'))"
fi

# Guard: must NOT still be pointing to nextcloud
if grep -q "nextcloud.kosmos.local" <<< "$config_content"; then
  fail "Playwright config still references 'nextcloud.kosmos.local' — must be updated to 'https://kosmos.local'"
fi

# ============================================================================
# (3) Playwright config has ignoreHTTPSErrors: true
# ============================================================================
echo "      - (3) checking Playwright config has 'ignoreHTTPSErrors: true'"

if ! grep -q "ignoreHTTPSErrors.*true" <<< "$config_content"; then
  fail "Playwright config must have 'ignoreHTTPSErrors: true' (required for self-signed mkcert certificates)"
fi

# ============================================================================
# (4) Playwright config has timeout >= 60000 (adequate for SSO flows)
# ============================================================================
echo "      - (4) checking Playwright config has timeout >= 60000"

# Extract the numeric value from a top-level timeout: <number> line (not inside expect: block)
timeout_value=$(grep -Eo 'timeout:\s*[0-9_]+' <<< "$config_content" | head -1 | grep -Eo '[0-9_]+' | tr -d '_' || true)

if [ -z "$timeout_value" ]; then
  fail "Playwright config does not define a top-level timeout"
fi

if [ "$timeout_value" -lt 60000 ]; then
  fail "Playwright config top-level timeout ($timeout_value ms) is less than 60000 ms — SSO redirects require at least 60s"
fi

# ============================================================================
# (5) specs/ directory exists
# ============================================================================
echo "      - (5) checking specs/ directory exists"

if [ ! -d "$SPECS_DIR" ]; then
  fail "Specs directory does not exist: $SPECS_DIR"
fi

# ============================================================================
# (6) wordpress-sso.spec.js exists
# ============================================================================
echo "      - (6) checking wordpress-sso.spec.js exists"

if [ ! -f "$SPEC_FILE" ]; then
  fail "WordPress SSO spec file does not exist: $SPEC_FILE"
fi

spec_content=$(cat "$SPEC_FILE")

# ============================================================================
# (7) Spec covers: navigation to kosmos.local
# ============================================================================
echo "      - (7) checking spec covers navigation to kosmos.local homepage"

if ! grep -Eq "kosmos\.local|homepage|navigates" <<< "$spec_content"; then
  fail "WordPress SSO spec must contain a test for navigating to kosmos.local (homepage)"
fi

# ============================================================================
# (8) Spec covers: Authentik login page assertion
# ============================================================================
echo "      - (8) checking spec covers Authentik login page assertion"

if ! grep -Eiq "authentik|login.page|unauthenticated" <<< "$spec_content"; then
  fail "WordPress SSO spec must contain a test asserting the Authentik login page is reached"
fi

# ============================================================================
# (9) Spec covers: SSO login with credentials
# ============================================================================
echo "      - (9) checking spec covers SSO login using credentials"

if ! grep -Eiq "AUTHENTIK_BOOTSTRAP_EMAIL|AUTHENTIK_BOOTSTRAP_PASSWORD|process\.env" <<< "$spec_content"; then
  fail "WordPress SSO spec must read credentials from environment variables (AUTHENTIK_BOOTSTRAP_EMAIL, AUTHENTIK_BOOTSTRAP_PASSWORD)"
fi

# ============================================================================
# (10) Spec covers: WordPress dashboard assertion after login
# ============================================================================
echo "      - (10) checking spec covers WordPress dashboard assertion after login"

if ! grep -Eiq "kosmos\.local|waitForURL|logged.in" <<< "$spec_content"; then
  fail "WordPress SSO spec must assert the user lands on WordPress after SSO login"
fi

# ============================================================================
# (11) Spec covers: logout flow
# ============================================================================
echo "      - (11) checking spec covers logout flow"

if ! grep -Eiq "logout|log.out|logs.out" <<< "$spec_content"; then
  fail "WordPress SSO spec must contain a test for the logout flow"
fi

# ============================================================================
# (11b) Logout test verifies user lands on WordPress front page after logout
#       Per PRODUCT.md: "When a user clicks to logout, it should be logged out
#       and redirected to the WordPress front page"
#       The custom invalidation flow (wordpress-provider-invalidation-flow) uses
#       a Redirect stage (static, https://www.kosmos.local/) so logout goes
#       directly to the WordPress front page — no Authentik confirmation screen.
# ============================================================================
echo "      - (11b) checking logout test verifies user lands on WordPress front page"

if ! grep -Eiq "kosmos\.local.*logout|logout.*kosmos\.local|WordPress front page|logs out user and returns to WordPress" <<< "$spec_content"; then
  fail "WordPress SSO logout test must verify the user lands on the WordPress front page (kosmos.local) after logout — not the Authentik confirmation page"
fi

# ============================================================================
# (12) Makefile has an e2e target
# ============================================================================
echo "      - (12) checking Makefile has an 'e2e' target"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

if ! grep -Eq "^e2e:" "$MAKEFILE_PATH"; then
  fail "Makefile does not define an 'e2e' target"
fi

e2e_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^e2e:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$e2e_target_body" ]; then
  fail "Could not read e2e target body from Makefile"
fi

# ============================================================================
# (13) e2e target runs npx playwright test
# ============================================================================
echo "      - (13) checking e2e target runs npx playwright test"

if ! grep -Eq "npx playwright test" <<< "$e2e_target_body"; then
  fail "Makefile e2e target must run 'npx playwright test'"
fi

# ============================================================================
# (14) e2e target runs from tests/e2e/ directory
# ============================================================================
echo "      - (14) checking e2e target runs from tests/e2e/ directory"

if ! grep -Eq "tests/e2e" <<< "$e2e_target_body"; then
  fail "Makefile e2e target must reference tests/e2e/ directory"
fi

# ============================================================================
# (15) e2e target supports optional FILE= parameter
# ============================================================================
echo "      - (15) checking e2e target supports optional FILE= parameter"

if ! grep -Eq "FILE" <<< "$e2e_target_body"; then
  fail "Makefile e2e target must support the optional FILE=<path> parameter for running a specific spec"
fi

# ============================================================================
# (16) test target includes e2e
# ============================================================================
echo "      - (16) checking 'test' target includes 'e2e'"

test_target_line=$(grep -E "^test:" "$MAKEFILE_PATH" || true)

if [ -z "$test_target_line" ]; then
  fail "Makefile does not define a 'test' target"
fi

if ! grep -Eq "^test:.*e2e" <<< "$test_target_line"; then
  fail "Makefile 'test' target must include 'e2e' as a dependency (e.g. 'test: integration e2e')"
fi

# ============================================================================
# (17) Spec covers: Dashboard link hidden before login
# ============================================================================
echo "      - (17) checking spec covers Dashboard link hidden before login"

if ! grep -q "Dashboard link is not visible before login" <<< "$spec_content"; then
  fail "WordPress SSO spec must contain a test 'Dashboard link is not visible before login'"
fi

# ============================================================================
# (18) Spec covers: Dashboard link visible after login with correct href
# ============================================================================
echo "      - (18) checking spec covers Dashboard link visible after login pointing to Authentik"

if ! grep -q "Dashboard link is visible after login" <<< "$spec_content"; then
  fail "WordPress SSO spec must contain a test for Dashboard link being visible after login"
fi

if ! grep -q "authentik.kosmos.local/if/user/" <<< "$spec_content"; then
  fail "WordPress SSO spec must assert the Dashboard link href contains 'authentik.kosmos.local/if/user/'"
fi

# ============================================================================
# (19) Spec covers: SSO login redirects to WordPress front page (not error page)
#      The existing test 'logs in user via Authentik SSO and lands on WordPress'
#      only checks the user is on kosmos.local — it does NOT assert the user
#      is on the front page (the login error page URL also contains kosmos.local).
#      This check ensures a dedicated test exists that asserts:
#        - URL does NOT contain 'login-error'
#        - URL does NOT contain 'wp-login.php'
# ============================================================================
echo "      - (19) checking spec covers SSO login redirects to front page (not error page)"

if ! grep -q "redirects to WordPress front page after SSO login" <<< "$spec_content"; then
  fail "WordPress SSO spec must contain a test 'redirects to WordPress front page after SSO login (not error page)' that asserts the user lands on the front page, not the login error page"
fi

if ! grep -q "login-error" <<< "$spec_content"; then
  fail "WordPress SSO spec must assert URL does not contain 'login-error' (catches any OIDC error including jwks-invalid-format)"
fi

if ! grep -q "wp-login.php" <<< "$spec_content"; then
  fail "WordPress SSO spec must assert URL does not contain 'wp-login.php' (user should NOT be on the login page after SSO)"
fi

# ============================================================================
# (20) wordpress-regular-user-sso.spec.js exists and is non-empty
# ============================================================================
echo "      - (20) checking wordpress-regular-user-sso.spec.js exists"

REGULAR_USER_SPEC_FILE="tests/e2e/specs/wordpress-regular-user-sso.spec.js"

if [ ! -s "$REGULAR_USER_SPEC_FILE" ]; then
  fail "Regular user SSO spec file does not exist or is empty: $REGULAR_USER_SPEC_FILE"
fi

# ============================================================================
# (21) Regular user spec reads AUTHENTIK_USER1_EMAIL from process.env
# ============================================================================
echo "      - (21) checking regular user spec reads AUTHENTIK_USER1_EMAIL"

regular_user_spec_content=$(cat "$REGULAR_USER_SPEC_FILE")

if ! grep -q "AUTHENTIK_USER1_EMAIL" <<< "$regular_user_spec_content"; then
  fail "Regular user SSO spec must read AUTHENTIK_USER1_EMAIL from process.env"
fi

if ! grep -q "AUTHENTIK_USER1_PASSWORD" <<< "$regular_user_spec_content"; then
  fail "Regular user SSO spec must read AUTHENTIK_USER1_PASSWORD from process.env"
fi

# ============================================================================
# (22) Shared helper tests/e2e/helpers/auth.js exists and exports loginViaAuthentik
# ============================================================================
echo "      - (22) checking shared auth helper exists and exports loginViaAuthentik"

AUTH_HELPER_FILE="tests/e2e/helpers/auth.js"

if [ ! -f "$AUTH_HELPER_FILE" ]; then
  fail "Shared auth helper does not exist: $AUTH_HELPER_FILE"
fi

if ! grep -q "loginViaAuthentik" "$AUTH_HELPER_FILE"; then
  fail "Shared auth helper must export loginViaAuthentik function"
fi

if ! grep -q "module\.exports\|exports\.\|export " "$AUTH_HELPER_FILE"; then
  fail "Shared auth helper must export functions (missing module.exports or export statement)"
fi

echo "    - e2e infrastructure wiring is valid"
