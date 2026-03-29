#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "ADMIN EMAIL UNIFICATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating admin email unification"

ENV_DIST_PATH=".env.dist"
E2E_SPEC_PATH="tests/e2e/specs/wordpress-sso.spec.js"
PRODUCT_MD_PATH=".ai/context/PRODUCT.md"
PROJ_SPEC_MD_PATH=".ai/context/PROJ_SPEC.md"

UNIFIED_ADMIN_EMAIL="admin@kosmos.local"

# ---------------------------------------------------------------------------
# 1. .env.dist has AUTHENTIK_BOOTSTRAP_EMAIL=admin@kosmos.local
# ---------------------------------------------------------------------------
echo "      - checking AUTHENTIK_BOOTSTRAP_EMAIL in .env.dist"

if [ ! -f "$ENV_DIST_PATH" ]; then
  fail "Missing $ENV_DIST_PATH"
fi

if ! grep -Eq "^AUTHENTIK_BOOTSTRAP_EMAIL=${UNIFIED_ADMIN_EMAIL}$" "$ENV_DIST_PATH"; then
  actual="$(grep '^AUTHENTIK_BOOTSTRAP_EMAIL=' "$ENV_DIST_PATH" || echo '<not found>')"
  fail "Expected AUTHENTIK_BOOTSTRAP_EMAIL=${UNIFIED_ADMIN_EMAIL} in .env.dist but got: $actual"
fi

# ---------------------------------------------------------------------------
# 2. .env.dist has WORDPRESS_ADMIN_EMAIL=admin@kosmos.local
# ---------------------------------------------------------------------------
echo "      - checking WORDPRESS_ADMIN_EMAIL in .env.dist"

if ! grep -Eq "^WORDPRESS_ADMIN_EMAIL=${UNIFIED_ADMIN_EMAIL}$" "$ENV_DIST_PATH"; then
  actual="$(grep '^WORDPRESS_ADMIN_EMAIL=' "$ENV_DIST_PATH" || echo '<not found>')"
  fail "Expected WORDPRESS_ADMIN_EMAIL=${UNIFIED_ADMIN_EMAIL} in .env.dist but got: $actual"
fi

# ---------------------------------------------------------------------------
# 3. Both email vars must be set to the same unified value
# ---------------------------------------------------------------------------
echo "      - checking both email vars are equal in .env.dist"

authentik_email="$(grep '^AUTHENTIK_BOOTSTRAP_EMAIL=' "$ENV_DIST_PATH" | cut -d= -f2)"
wordpress_email="$(grep '^WORDPRESS_ADMIN_EMAIL=' "$ENV_DIST_PATH" | cut -d= -f2)"

if [ "$authentik_email" != "$wordpress_email" ]; then
  fail "AUTHENTIK_BOOTSTRAP_EMAIL ($authentik_email) and WORDPRESS_ADMIN_EMAIL ($wordpress_email) must be equal in .env.dist"
fi

# ---------------------------------------------------------------------------
# 4. e2e test fallback default uses admin@kosmos.local (not admin@authentik.local)
# ---------------------------------------------------------------------------
echo "      - checking e2e test fallback default in $E2E_SPEC_PATH"

if [ ! -f "$E2E_SPEC_PATH" ]; then
  fail "Missing e2e spec file: $E2E_SPEC_PATH"
fi

if grep -Fq "'admin@authentik.local'" "$E2E_SPEC_PATH"; then
  fail "e2e spec $E2E_SPEC_PATH still uses old fallback 'admin@authentik.local' — update to '$UNIFIED_ADMIN_EMAIL'"
fi

if ! grep -Fq "'${UNIFIED_ADMIN_EMAIL}'" "$E2E_SPEC_PATH"; then
  fail "e2e spec $E2E_SPEC_PATH does not contain the unified fallback default '${UNIFIED_ADMIN_EMAIL}'"
fi

# Specifically verify the AUTHENTIK_EMAIL fallback default line uses the unified email
if ! grep -Eq "AUTHENTIK_EMAIL\s*=.*process\.env\.AUTHENTIK_BOOTSTRAP_EMAIL\s*\|\|\s*'${UNIFIED_ADMIN_EMAIL}'" "$E2E_SPEC_PATH"; then
  actual="$(grep 'AUTHENTIK_EMAIL' "$E2E_SPEC_PATH" || echo '<not found>')"
  fail "AUTHENTIK_EMAIL fallback in $E2E_SPEC_PATH must use '${UNIFIED_ADMIN_EMAIL}'. Got: $actual"
fi

# ---------------------------------------------------------------------------
# 5. PRODUCT.md contains a Platform Admin section
# ---------------------------------------------------------------------------
echo "      - checking Platform Admin section in $PRODUCT_MD_PATH"

if [ ! -f "$PRODUCT_MD_PATH" ]; then
  fail "Missing $PRODUCT_MD_PATH"
fi

if ! grep -Eq '^## Platform Admin' "$PRODUCT_MD_PATH"; then
  fail "$PRODUCT_MD_PATH is missing '## Platform Admin' section"
fi

# ---------------------------------------------------------------------------
# 6. PRODUCT.md mentions kosmos-admins as the source of truth for admin access
# ---------------------------------------------------------------------------
echo "      - checking kosmos-admins group source-of-truth in $PRODUCT_MD_PATH"

if ! grep -Fq 'kosmos-admins' "$PRODUCT_MD_PATH"; then
  fail "$PRODUCT_MD_PATH must mention the 'kosmos-admins' group as the source of truth for admin access"
fi

if ! grep -Eq 'kosmos-admins.*source of truth|source of truth.*kosmos-admins' "$PRODUCT_MD_PATH"; then
  fail "$PRODUCT_MD_PATH must describe 'kosmos-admins' as the source of truth for platform-wide admin access"
fi

# ---------------------------------------------------------------------------
# 7. PRODUCT.md states apps must map kosmos-admins to admin role via OIDC
# ---------------------------------------------------------------------------
echo "      - checking kosmos-admins OIDC role mapping requirement in $PRODUCT_MD_PATH"

if ! grep -Eq 'kosmos-admins.*admin role|map.*kosmos-admins.*admin' "$PRODUCT_MD_PATH"; then
  fail "$PRODUCT_MD_PATH must state that apps must map 'kosmos-admins' group membership to the app's highest admin role via OIDC"
fi

# ---------------------------------------------------------------------------
# 8. PROJ_SPEC.md mentions admin email consistency requirement across apps
# ---------------------------------------------------------------------------
echo "      - checking admin email consistency requirement in $PROJ_SPEC_MD_PATH"

if [ ! -f "$PROJ_SPEC_MD_PATH" ]; then
  fail "Missing $PROJ_SPEC_MD_PATH"
fi

if ! grep -Eq 'admin.*email.*consistent|email.*consistent.*apps|AUTHENTIK_BOOTSTRAP_EMAIL.*same.*default|same.*default.*admin.*email' "$PROJ_SPEC_MD_PATH"; then
  fail "$PROJ_SPEC_MD_PATH must document that AUTHENTIK_BOOTSTRAP_EMAIL and all app-specific admin email variables must use the same default value in .env.dist"
fi

echo "    - admin email unification is valid"
