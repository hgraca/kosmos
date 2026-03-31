#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "E2E REGISTRATION INFRASTRUCTURE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress registration e2e infrastructure"

SPEC_FILE="tests/e2e/specs/wordpress-registration-sso.spec.js"

# ============================================================================
# (1) Spec file exists and is non-empty
# ============================================================================
echo "      - (1) checking spec file exists and is non-empty"

if [ ! -s "$SPEC_FILE" ]; then
  fail "WordPress registration e2e spec does not exist or is empty: $SPEC_FILE"
fi

spec_content=$(cat "$SPEC_FILE")

# ============================================================================
# (2) Spec uses test.describe.serial() for sequential test execution
# ============================================================================
echo "      - (2) checking spec uses test.describe.serial()"

if ! grep -q "test\.describe\.serial" <<< "$spec_content"; then
  fail "Spec must use 'test.describe.serial()' for sequential test flow (registration must complete before login attempt)"
fi

# ============================================================================
# (3) Spec imports loginViaAuthentik from ../helpers/auth
# ============================================================================
echo "      - (3) checking spec imports loginViaAuthentik from ../helpers/auth"

if ! grep -q "loginViaAuthentik" <<< "$spec_content"; then
  fail "Spec must import 'loginViaAuthentik' from the shared helpers/auth module"
fi

if ! grep -q "\.\./helpers/auth" <<< "$spec_content"; then
  fail "Spec must import from '../helpers/auth' (shared helper path)"
fi

# ============================================================================
# (4) Spec contains a test that navigates to /register and verifies the form
# ============================================================================
echo "      - (4) checking spec contains a registration form display test"

if ! grep -q "/register" <<< "$spec_content"; then
  fail "Spec must contain a test that navigates to '/register' (WordPress registration page)"
fi

# ============================================================================
# (5) Spec contains a form submission test with success message assertion
# ============================================================================
echo "      - (5) checking spec contains form submission test with success message"

if ! grep -q "Account created successfully" <<< "$spec_content"; then
  fail "Spec must contain a test that asserts the success message 'Account created successfully' after form submission"
fi

# ============================================================================
# (6) Spec contains a test that uses loginViaAuthentik after registration
# ============================================================================
echo "      - (6) checking spec uses loginViaAuthentik to log in after registration"

if ! grep -Eq "loginViaAuthentik\s*\(" <<< "$spec_content"; then
  fail "Spec must call 'loginViaAuthentik(...)' to perform SSO login after registration"
fi

# ============================================================================
# (7) Spec asserts URL does not contain login-error or wp-login.php after login
# ============================================================================
echo "      - (7) checking spec asserts URL does not contain login-error and wp-login.php after SSO login"

if ! grep -q "login-error" <<< "$spec_content"; then
  fail "Spec must assert URL does not contain 'login-error' after SSO login (catches OIDC errors)"
fi

if ! grep -q "wp-login.php" <<< "$spec_content"; then
  fail "Spec must assert URL does not contain 'wp-login.php' after SSO login (user should be on front page)"
fi

# ============================================================================
# (8) Spec contains a logout test that extracts Logout href, navigates, and
#     asserts Login link reappears
# ============================================================================
echo "      - (8) checking spec contains logout flow test"

if ! grep -Eiq "logout" <<< "$spec_content"; then
  fail "Spec must contain a test covering the logout flow"
fi

if ! grep -q "logoutHref\|logout.*href\|Logout.*href\|href.*[Ll]ogout" <<< "$spec_content"; then
  fail "Spec must extract the Logout href from the DOM to navigate to the logout URL (CSS-hidden sub-menu pattern)"
fi

if ! grep -q "Login" <<< "$spec_content"; then
  fail "Spec must assert that the Login link reappears after logout (confirms user is logged out)"
fi

# ============================================================================
# (9) Spec generates unique test credentials at runtime (e.g., Date.now())
# ============================================================================
echo "      - (9) checking spec generates unique test credentials"

if ! grep -Eq "Date\.now\(\)|Math\.random\(\)|crypto|uuid|timestamp" <<< "$spec_content"; then
  fail "Spec must generate unique test credentials at runtime (e.g., using Date.now() or similar) to avoid collisions with seeded users"
fi

# ============================================================================
# (10) Spec does NOT contain hardcoded passwords
#      Passwords must be generated at test time — no string literals that look
#      like a real password (e.g., 'TestPassword123', 'Pa\$\$w0rd', etc.).
#      The pattern checks for quoted alphanumeric strings of 8+ chars that are
#      assigned to a password-related variable — a common hardcoding mistake.
# ============================================================================
echo "      - (10) checking spec does NOT contain hardcoded passwords"

if grep -Eiq "password\s*=\s*['\"][A-Za-z0-9!@#\$%^&*_+=\-]{8,}['\"]" <<< "$spec_content"; then
  fail "Spec must NOT contain hardcoded password literals — passwords must be generated at test time"
fi

echo "    - WordPress registration e2e infrastructure is valid"
