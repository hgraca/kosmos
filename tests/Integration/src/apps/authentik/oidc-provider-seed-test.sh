#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK OIDC PROVIDER SEED TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik OIDC provider seed script"

SEED_SCRIPT="src/apps/authentik/scripts/seed.sh"
ENV_DIST_FILE=".env.dist"

# ============================================================================
# (a) Script exists and is executable
# ============================================================================
echo "      - (a) checking seed script exists and is executable"
if [ ! -f "$SEED_SCRIPT" ]; then
  fail "Authentik seed script does not exist: $SEED_SCRIPT"
fi

if [ ! -x "$SEED_SCRIPT" ]; then
  fail "Authentik seed script is not executable: $SEED_SCRIPT"
fi

seed_content=$(cat "$SEED_SCRIPT")

# ============================================================================
# (b) References correct API endpoints
# ============================================================================
echo "      - (b) checking seed script references correct Authentik API endpoints"

if ! grep -q "/api/v3/providers/oauth2/" <<< "$seed_content"; then
  fail "Seed script must reference the OAuth2 providers API endpoint: /api/v3/providers/oauth2/"
fi

if ! grep -q "/api/v3/core/applications/" <<< "$seed_content"; then
  fail "Seed script must reference the core applications API endpoint: /api/v3/core/applications/"
fi

if ! grep -q "/api/v3/flows/instances/" <<< "$seed_content"; then
  fail "Seed script must reference the flows instances API endpoint: /api/v3/flows/instances/"
fi

if ! grep -q "/api/v3/propertymappings/" <<< "$seed_content"; then
  fail "Seed script must reference the property mappings API endpoint: /api/v3/propertymappings/"
fi

# ============================================================================
# (c) Uses AUTHENTIK_BOOTSTRAP_TOKEN for auth
# ============================================================================
echo "      - (c) checking seed script uses AUTHENTIK_BOOTSTRAP_TOKEN for API authentication"

if ! grep -q "AUTHENTIK_BOOTSTRAP_TOKEN" <<< "$seed_content"; then
  fail "Seed script must use AUTHENTIK_BOOTSTRAP_TOKEN for Authentik API authentication"
fi

# Ensure token is used in Authorization header (Bearer token pattern)
if ! grep -q "Authorization.*Bearer.*AUTHENTIK_BOOTSTRAP_TOKEN\|Authorization.*AUTHENTIK_BOOTSTRAP_TOKEN\|AUTHENTIK_BOOTSTRAP_TOKEN.*Authorization" <<< "$seed_content"; then
  fail "Seed script must pass AUTHENTIK_BOOTSTRAP_TOKEN as a Bearer token in the Authorization header"
fi

# ============================================================================
# (d) Idempotency — checks for existing provider/application before creating
#     Must use exact match filters: ?name=wordpress and ?slug=wordpress
#     NOT ?search= (broad text search causes false positives)
# ============================================================================
echo "      - (d) checking idempotency guards use exact-match filters (?name= and ?slug=)"

if ! grep -q "?name=wordpress\|?name=wordpress" <<< "$seed_content"; then
  fail "Seed script must check for existing OAuth2 Provider using exact name filter: ?name=wordpress (NOT ?search=)"
fi

if ! grep -q "?slug=wordpress\|?slug=wordpress" <<< "$seed_content"; then
  fail "Seed script must check for existing Application using exact slug filter: ?slug=wordpress (NOT ?search=)"
fi

# Guard against using broad ?search= parameter (would cause false positives)
if grep -q "?search=wordpress\|search=wordpress" <<< "$seed_content"; then
  fail "Seed script must NOT use ?search=wordpress — this is a broad text search that may return false positives (e.g., wordpress-staging). Use ?name=wordpress for the provider and ?slug=wordpress for the application."
fi

# ============================================================================
# (e) Reads WORDPRESS_OIDC_CLIENT_ID and WORDPRESS_OIDC_CLIENT_SECRET from env
# ============================================================================
echo "      - (e) checking seed script reads OIDC credentials from environment variables"

if ! grep -q "WORDPRESS_OIDC_CLIENT_ID" <<< "$seed_content"; then
  fail "Seed script must read WORDPRESS_OIDC_CLIENT_ID from environment"
fi

if ! grep -q "WORDPRESS_OIDC_CLIENT_SECRET" <<< "$seed_content"; then
  fail "Seed script must read WORDPRESS_OIDC_CLIENT_SECRET from environment"
fi

# ============================================================================
# (f) Uses application slug 'wordpress'
# ============================================================================
echo "      - (f) checking seed script uses application slug 'wordpress'"

if ! grep -q '"slug".*"wordpress"\|slug.*wordpress\|wordpress.*slug' <<< "$seed_content"; then
  fail "Seed script must use the application slug 'wordpress' when creating the Authentik Application"
fi

# ============================================================================
# (g) Waits for both deployment/authentik AND deployment/authentik-worker rollout
# ============================================================================
echo "      - (g) checking seed script waits for both authentik and authentik-worker rollout"

if ! grep -q "rollout status.*deployment/authentik\|deployment/authentik.*rollout status" <<< "$seed_content"; then
  fail "Seed script must wait for deployment/authentik rollout status before calling the API"
fi

if ! grep -q "rollout status.*deployment/authentik-worker\|deployment/authentik-worker.*rollout status" <<< "$seed_content"; then
  fail "Seed script must wait for deployment/authentik-worker rollout status — server-only readiness can leave flow processing incomplete (MEMORY: 2026-03-25)"
fi

# ============================================================================
# (h) Includes both redirect URIs: kosmos.local AND www.kosmos.local
#     Both are required because WordPress siteurl is www.kosmos.local but both
#     hostnames are valid ingress targets (ARCH-2026-03-28-001 §Q4)
# ============================================================================
echo "      - (h) checking seed script includes both redirect URIs (kosmos.local and www.kosmos.local)"

if ! grep -q "kosmos.local/wp-admin/admin-ajax.php" <<< "$seed_content"; then
  fail "Seed script must include the OIDC redirect URI for kosmos.local: https://kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize"
fi

if ! grep -q "www.kosmos.local/wp-admin/admin-ajax.php" <<< "$seed_content"; then
  fail "Seed script must include the OIDC redirect URI for www.kosmos.local: https://www.kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize — WordPress siteurl is set to www.kosmos.local and the OIDC plugin derives redirect_uri from admin_url()"
fi

# The redirect URI action name must use hyphens, not underscores
# (MEMORY: 2026-03-28 — the openid-connect-generic plugin registers the AJAX action with hyphens)
if grep -q "action=openid_connect_authorize" <<< "$seed_content"; then
  fail "Redirect URI action name must use hyphens: action=openid-connect-authorize (NOT underscores: action=openid_connect_authorize). The openid-connect-generic plugin registers its AJAX handler with hyphens."
fi

if ! grep -q "action=openid-connect-authorize" <<< "$seed_content"; then
  fail "Redirect URI must use the correct action name with hyphens: action=openid-connect-authorize"
fi

# ============================================================================
# (i) Does NOT use curl -k or --insecure
#     TLS validation must not be suppressed — mkcert CA is in host trust store
# ============================================================================
echo "      - (i) checking seed script does NOT use curl -k or --insecure"

if grep -q "curl -k \|curl.*--insecure\| -k " <<< "$seed_content"; then
  fail "Seed script must NOT use 'curl -k' or '--insecure'. TLS certificate errors must surface as real configuration failures (missing mkcert CA, stale CA, DNS issue). See ARCH-2026-03-28-001 §Q1."
fi

# ============================================================================
# (j) Guards for jq and curl availability
# ============================================================================
echo "      - (j) checking seed script guards for jq and curl availability"

if ! grep -q "command -v jq\|which jq\|type jq" <<< "$seed_content"; then
  fail "Seed script must guard for 'jq' availability at the top, failing with a clear error if missing"
fi

if ! grep -q "command -v curl\|which curl\|type curl" <<< "$seed_content"; then
  fail "Seed script must guard for 'curl' availability at the top, failing with a clear error if missing"
fi

# ============================================================================
# Additional: set -euo pipefail safety
# ============================================================================
echo "      - checking seed script uses set -euo pipefail"

if ! grep -q "set -euo pipefail" <<< "$seed_content"; then
  fail "Seed script must use 'set -euo pipefail' for safety"
fi

# ============================================================================
# Additional: Uses property mappings (scope lookup)
#             Without property_mappings the OIDC token contains only 'sub'
# ============================================================================
echo "      - checking seed script includes property_mappings (scope lookup)"

if ! grep -q "scope_name\|property_mappings\|openid.*email.*profile\|scope.*openid" <<< "$seed_content"; then
  fail "Seed script must look up and include OIDC property mappings (scope_name: openid, email, profile). Omitting property_mappings creates a Provider with no claims beyond 'sub'. See ARCH-2026-03-28-001 §Q3."
fi

# ============================================================================
# Additional: Uses the custom invalidation flow (not the built-in default)
#             The WordPress OIDC provider must use the custom flow with slug
#             'wordpress-provider-invalidation-flow' as its invalidation_flow.
#             This custom flow contains a RedirectStage that sends users to
#             https://www.kosmos.local/ after logout, replacing the built-in
#             'default-provider-invalidation-flow' (which lands on Authentik
#             login page). See ARCH-2026-03-29-001 and backlog Task 1.
# ============================================================================
echo "      - checking seed script uses custom invalidation flow 'wordpress-provider-invalidation-flow'"

if ! grep -q "wordpress-provider-invalidation-flow" <<< "$seed_content"; then
  fail "Seed script must use the custom invalidation flow with slug 'wordpress-provider-invalidation-flow' as the invalidation_flow on the WordPress OIDC provider. The built-in 'default-provider-invalidation-flow' redirects to the Authentik login page — use the custom flow that redirects to https://www.kosmos.local/ instead."
fi

if ! grep -q "invalidation_flow" <<< "$seed_content"; then
  fail "Seed script must reference 'invalidation_flow' in the OIDC provider payload, using the custom flow PK from 'wordpress-provider-invalidation-flow'"
fi

# ============================================================================
# Additional: Sets issuer_mode=global on the WordPress OIDC provider
#             Without issuer_mode=global, the JWT iss claim is scoped to the
#             application (e.g., "http://authentik/application/o/wordpress/")
#             rather than the global issuer URL (https://authentik.kosmos.local/).
#             A mismatched iss claim breaks RP-initiated logout because the
#             id_token_hint validation compares iss against OIDC_ISSUER.
# ============================================================================
echo "      - checking seed script sets issuer_mode=global on the WordPress OIDC provider"

if ! grep -q 'issuer_mode.*global\|"issuer_mode".*"global"' <<< "$seed_content"; then
  fail "Seed script must set issuer_mode=global on the WordPress OIDC provider (PATCH call). Without it, the JWT iss claim does not match OIDC_ISSUER (https://authentik.kosmos.local/), breaking RP-initiated logout id_token_hint validation."
fi

# ============================================================================
# Additional: Includes post-logout redirect URIs (kosmos.local/ and www.kosmos.local/)
#             Authentik validates post_logout_redirect_uri against redirect_uris.
#             The OIDC plugin sends home_url() (https://www.kosmos.local/) as the
#             post_logout_redirect_uri — both variants must be registered.
# ============================================================================
echo "      - checking seed script includes post-logout redirect URIs"

if ! grep -q 'https://kosmos.local/' <<< "$seed_content"; then
  fail "Seed script must include post-logout redirect URI: https://kosmos.local/ (Step 9)"
fi

if ! grep -q 'https://www.kosmos.local/' <<< "$seed_content"; then
  fail "Seed script must include post-logout redirect URI: https://www.kosmos.local/ (Step 9)"
fi

# ============================================================================
# Additional: Verifies DNS resolution before polling health endpoint
# ============================================================================
echo "      - checking seed script includes DNS resolution check"

if ! grep -q "getent hosts\|host authentik\|nslookup\|dig " <<< "$seed_content"; then
  fail "Seed script must verify 'authentik.kosmos.local' resolves before polling the health endpoint. See ARCH-2026-03-28-001 §Q1."
fi

# ============================================================================
# Additional: Polls Authentik health endpoint through ingress
# ============================================================================
echo "      - checking seed script polls Authentik health endpoint through ingress"

if ! grep -q "health/ready\|/-/health/" <<< "$seed_content"; then
  fail "Seed script must poll https://authentik.kosmos.local/-/health/ready/ through the ingress after rollout completes. See ARCH-2026-03-28-001 §Q2."
fi

# ============================================================================
# (k) Uses certificate keypair for signing_key
#
# The JWKS endpoint (/application/o/wordpress/jwks/) returns {} (empty JSON,
# no 'keys' array) when no signing_key is configured on the provider. This
# breaks WordPress SSO login with a 'jwks-invalid-format' error.
#
# Three structural requirements must be present in the seed script:
#   1. Step 3c: Look up the Authentik self-signed certificate keypair via
#      GET /api/v3/crypto/certificatekeypairs/ to obtain a signing key PK.
#   2. Step 5:  Include signing_key in the provider creation payload so new
#      providers are created with a signing key from the start.
#   3. Step 8d: Convergence PATCH — read the current signing_key from the
#      provider detail and PATCH if null or mismatched. This ensures existing
#      providers (created before this fix) also converge to the correct state
#      on the next 'make apply' run.
# ============================================================================
echo "      - (k) checking seed script uses certificate keypair for signing_key"

# (k.1) Step 3c must exist: seed script must call the certificatekeypairs API
if ! grep -q "/api/v3/crypto/certificatekeypairs/" <<< "$seed_content"; then
  fail "Seed script must look up the Authentik self-signed certificate keypair via GET /api/v3/crypto/certificatekeypairs/ (Step 3c). Without a signing_key the JWKS endpoint returns {} and WordPress SSO fails with 'jwks-invalid-format'."
fi

# (k.2) Step 5 must include signing_key in the provider creation payload
if ! grep -q "signing_key" <<< "$seed_content"; then
  fail "Seed script must include 'signing_key' in the OAuth2 provider creation payload (Step 5) and/or in a convergence PATCH step (Step 8d). The field is absent — the JWKS endpoint will return {} for any provider created or left without a signing key."
fi

# (k.3) Step 8d must exist: convergence PATCH for signing_key on existing providers
# Verify a PATCH call references signing_key (convergence step), following the
# same read-compare-PATCH pattern as Step 8 (issuer_mode) and Step 8b (invalidation_flow).
if ! grep -q 'signing_key.*PATCH\|PATCH.*signing_key\|"signing_key".*patch_payload\|patch_payload.*signing_key' <<< "$seed_content"; then
  fail "Seed script must include a convergence PATCH step (Step 8d) that reads the current signing_key from the provider detail and PATCHes if null or mismatched. Existing providers will keep returning {} from the JWKS endpoint without this convergence step."
fi

# ============================================================================
# Additional: Step 1 retry loop suppresses authentik_api errors with || true
#
# The retry loop in Step 1 calls authentik_api (which uses curl --fail-with-body).
# When Authentik returns an HTTP error (5xx during initialization), curl exits
# with code 22. Without '|| true', set -euo pipefail at the top of the script
# immediately aborts — the retry loop never gets a chance to iterate.
#
# The fix is to append '|| true' to the authentik_api call inside the retry
# loop so that curl failures don't abort the script, allowing the loop to
# continue retrying.
# ============================================================================
echo "      - Step 1 retry loop suppresses authentik_api errors with || true"

step1_section=$(awk '/Step 1:/{found=1} /Step 2:/{found=0} found{print}' "$SEED_SCRIPT")

if [ -z "$step1_section" ]; then
  fail "Could not extract Step 1 section from seed script (between 'Step 1:' and 'Step 2:'). Cannot verify retry loop error suppression."
fi

if ! echo "$step1_section" | grep -q 'authentik_api.*|| true\|authentik_api.*||true'; then
  fail "Step 1 retry loop must suppress authentik_api errors with '|| true'. Without it, curl --fail-with-body exits with code 22 on HTTP errors, and set -euo pipefail aborts the script before the retry loop can iterate. Fix: append '|| true' to the authentik_api call inside the retry loop."
fi

echo "    - authentik OIDC provider seed script is valid"
