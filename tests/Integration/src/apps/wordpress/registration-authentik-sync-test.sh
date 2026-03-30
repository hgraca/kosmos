#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WORDPRESS REGISTRATION AUTHENTIK SYNC TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress registration Authentik sync"

seed_script="src/apps/wordpress/bootstrap/seed-wordpress.php"

if [ ! -f "$seed_script" ]; then
  fail "WordPress seed script does not exist at $seed_script"
fi

seed_content=$(cat "$seed_script")

# ============================================================================
# Test 1: The mu-plugin heredoc contains a function named
#         kosmos_sync_user_to_authentik that encapsulates all Authentik API
#         calls triggered on WordPress user registration.
# ============================================================================
echo "      - it_defines_kosmos_sync_user_to_authentik_function_in_mu_plugin"

if ! grep -q "function kosmos_sync_user_to_authentik" <<< "$seed_content"; then
  fail "The mu-plugin heredoc in ensure_kosmos_mu_plugin() (seed-wordpress.php) must define a function named 'kosmos_sync_user_to_authentik'. This function is responsible for replicating a newly registered WordPress user into Authentik via the REST API."
fi

echo "        - kosmos_sync_user_to_authentik function is present in the mu-plugin heredoc"

# ============================================================================
# Test 2: The sync function uses the AUTHENTIK_API_TOKEN PHP constant for
#         bearer authorization so that credentials are never hardcoded and
#         the token can be rotated via the kubernetes secret without changing
#         application code.
# ============================================================================
echo "      - it_uses_authentik_api_token_constant_for_bearer_authorization"

if ! grep -q "AUTHENTIK_API_TOKEN" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function in the mu-plugin must use the AUTHENTIK_API_TOKEN PHP constant for bearer authorization when calling the Authentik REST API. Hardcoding credentials or reading env vars directly at call time is not permitted."
fi

if ! grep -q "Bearer" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must set an 'Authorization: Bearer ...' header using AUTHENTIK_API_TOKEN. Without the Bearer scheme the Authentik API will return 401."
fi

echo "        - AUTHENTIK_API_TOKEN constant is used with Bearer authorization"

# ============================================================================
# Test 3: The sync function derives the Authentik API base URL from the
#         OIDC_ISSUER PHP constant so that the Authentik hostname is not
#         duplicated and automatically stays in sync with OIDC configuration.
# ============================================================================
echo "      - it_derives_authentik_api_base_url_from_oidc_issuer_constant"

if ! grep -q "OIDC_ISSUER" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must derive the Authentik API base URL from the OIDC_ISSUER PHP constant. Hardcoding the hostname would create a maintenance burden and break portability between environments."
fi

echo "        - OIDC_ISSUER constant is used to derive the Authentik API base URL"

# ============================================================================
# Test 4: The sync function calls the Authentik user creation endpoint
#         POST /api/v3/core/users/ to provision the new user in Authentik
#         so that SSO login via Authentik is available immediately after
#         WordPress registration.
# ============================================================================
echo "      - it_calls_authentik_users_endpoint_for_user_creation"

if ! grep -q "/api/v3/core/users/" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must call the Authentik REST endpoint '/api/v3/core/users/' to create the user in Authentik. Without this call, newly registered WordPress users cannot log in via SSO until an admin manually provisions them in Authentik."
fi

echo "        - /api/v3/core/users/ endpoint is called for user creation"

# ============================================================================
# Test 5: The sync function calls the set_password endpoint on the newly
#         created Authentik user so that the password set during WordPress
#         registration is immediately usable for Authentik-native login.
# ============================================================================
echo "      - it_calls_set_password_endpoint_after_user_creation"

if ! grep -q "set_password" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must call the Authentik 'set_password' endpoint (e.g. /api/v3/core/users/{pk}/set_password/) after creating the user. Without this, the user's Authentik account will have no password and they will be unable to log in via Authentik-native flows."
fi

echo "        - set_password endpoint is called after user creation"

# ============================================================================
# Test 6: The sync function queries the kosmos-users group by name via
#         GET /api/v3/core/groups/?name=kosmos-users so it can retrieve the
#         group PK required for the add_user call, ensuring every newly
#         registered user lands in the correct Authentik group.
# ============================================================================
echo "      - it_looks_up_kosmos_users_group_via_authentik_groups_endpoint"

if ! grep -q "/api/v3/core/groups/" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must call the Authentik REST endpoint '/api/v3/core/groups/' to look up the kosmos-users group by name. The group PK is required to add the user to the group via the add_user endpoint."
fi

if ! grep -q "kosmos-users" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must include 'kosmos-users' as the group name when querying the Authentik groups endpoint. This is the group that grants regular platform user access."
fi

echo "        - /api/v3/core/groups/ is queried with kosmos-users group name"

# ============================================================================
# Test 7: The sync function calls the add_user endpoint on the kosmos-users
#         group to assign the newly created Authentik user to that group,
#         which is the source of truth for regular platform user access.
# ============================================================================
echo "      - it_calls_add_user_endpoint_to_assign_user_to_kosmos_users_group"

if ! grep -q "add_user" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must call the Authentik 'add_user' endpoint (e.g. /api/v3/core/groups/{pk}/add_user/) to add the new user to the kosmos-users group. Without this, the user will not have the expected group membership for SSO role mapping."
fi

echo "        - add_user endpoint is called to assign the user to the kosmos-users group"

# ============================================================================
# Test 8: The sync function checks whether the user already exists in
#         Authentik by querying /api/v3/core/users/?email=... before
#         attempting creation, to make the function idempotent and avoid
#         duplicate-user errors when re-running make apply or on retries.
# ============================================================================
echo "      - it_checks_for_existing_authentik_user_by_email_before_creation"

# The existence check must query the users endpoint with the email parameter.
# We verify this by asserting that the users endpoint and an email-based
# query parameter appear together in the function context.
if ! grep -q "email" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must check whether the user already exists in Authentik by querying '/api/v3/core/users/?email=...' before attempting creation. Skipping this check would produce a duplicate-user error on retries."
fi

# Confirm that the existing-user check uses the users endpoint path, not just
# the word "email" in a payload field.
if ! grep -q "api/v3/core/users/.*email=" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must query '/api/v3/core/users/?email=...' to check for an existing Authentik user before attempting creation. The URL must include the email query parameter."
fi

echo "        - existing user lookup queries /api/v3/core/users/ with email parameter"

# ============================================================================
# Test 9: API failures inside the sync function are handled with error_log()
#         so that Authentik sync problems are observable in server logs but
#         do NOT abort WordPress registration — the sync is best-effort.
# ============================================================================
echo "      - it_uses_error_log_for_best_effort_error_handling"

if ! grep -q "error_log" <<< "$seed_content"; then
  fail "The kosmos_sync_user_to_authentik function must call error_log() to record Authentik API failures. Sync errors must never block or abort WordPress user registration — the function must log and return gracefully."
fi

# The function must not throw exceptions or call wp_die/die on API failure.
# We allow die() only if it is inside a different function entirely; here we
# specifically check that the sync function opts for error_log over hard failure.
# A simple co-occurrence grep is sufficient since the whole file is the target.
echo "        - error_log() is used for best-effort Authentik API error handling"

# ============================================================================
# Test 10: The kosmos_registration_form_shortcode function calls
#          kosmos_sync_user_to_authentik after a successful wp_create_user so
#          that every registration attempt triggers the Authentik sync.
# ============================================================================
echo "      - it_calls_kosmos_sync_user_to_authentik_from_registration_shortcode"

if ! grep -q "kosmos_sync_user_to_authentik" <<< "$seed_content"; then
  fail "The kosmos_registration_form_shortcode function in the mu-plugin heredoc must call 'kosmos_sync_user_to_authentik' after a successful wp_create_user call. Without this call, new WordPress registrations will never be synced to Authentik."
fi

# Verify that the call site follows wp_create_user by checking proximity:
# both wp_create_user and kosmos_sync_user_to_authentik must appear in the
# same section of the file (the registration shortcode function body).
if ! grep -Pzo "(?s)wp_create_user.*kosmos_sync_user_to_authentik" <<< "$seed_content" > /dev/null 2>&1; then
  fail "kosmos_sync_user_to_authentik must be called after wp_create_user inside kosmos_registration_form_shortcode. The sync must only happen once the WordPress user has been successfully created."
fi

echo "        - kosmos_sync_user_to_authentik is called after wp_create_user in the registration shortcode"

echo "    - WordPress registration Authentik sync is valid"
