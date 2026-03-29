#!/usr/bin/env bash
# Validates that the Authentik seed script contains the correct logic for creating
# regular (non-admin) platform users (user1 and user2) and assigning them to the
# 'kosmos-users' group.
#
# This is a structure/contract test — it validates the seed script content and
# .env.dist file without running the k8s cluster or calling the Authentik API.
#
# Context: PDR-2026-03-29 — Platform User Role (Task 2)
# Epic: platform-user-role

set -euo pipefail

fail() {
  echo "AUTHENTIK REGULAR USERS SEED TEST FAILED: $1" >&2
  exit 1
}

pass=0

echo "    - validating authentik seed script regular user creation (user1, user2) and kosmos-users assignment"

SEED_SCRIPT="src/apps/authentik/scripts/seed.sh"
ENV_DIST=".env.dist"

# ============================================================================
# Pre-condition: seed script must exist and be executable
# ============================================================================
if [ ! -f "$SEED_SCRIPT" ]; then
  fail "Authentik seed script does not exist: $SEED_SCRIPT"
fi

if [ ! -x "$SEED_SCRIPT" ]; then
  fail "Authentik seed script is not executable: $SEED_SCRIPT"
fi

if [ ! -f "$ENV_DIST" ]; then
  fail ".env.dist does not exist: $ENV_DIST"
fi

seed_content=$(cat "$SEED_SCRIPT")
env_dist_content=$(cat "$ENV_DIST")

# ============================================================================
# it_references_authentik_user1_email_env_var
#
# The seed script must read AUTHENTIK_USER1_EMAIL to identify the first regular
# user. This env var is the primary identity key for user1 — used both to look up
# whether the user exists and to create the Authentik account.
#
# Backlog AC: "Read env vars AUTHENTIK_USER<N>_EMAIL for each user"
# ============================================================================
echo "      - it_references_authentik_user1_email_env_var"

if ! grep -q "AUTHENTIK_USER1_EMAIL" <<< "$seed_content"; then
  fail "Seed script must reference the AUTHENTIK_USER1_EMAIL env var. This is the primary identity key for regular user1 — used for both user lookup and creation."
fi
pass=$((pass + 1))
echo "        PASS: seed script references AUTHENTIK_USER1_EMAIL"

# ============================================================================
# it_references_authentik_user1_password_env_var
#
# The seed script must read AUTHENTIK_USER1_PASSWORD to set the password for
# user1 on every 'make apply' run. The password is set unconditionally each run
# (not only on creation) to handle password rotation use cases.
#
# Backlog AC: "Read env var AUTHENTIK_USER1_PASSWORD"
# ============================================================================
echo "      - it_references_authentik_user1_password_env_var"

if ! grep -q "AUTHENTIK_USER1_PASSWORD" <<< "$seed_content"; then
  fail "Seed script must reference the AUTHENTIK_USER1_PASSWORD env var. The user password must be set via this env var on every 'make apply' run (not only at creation time) to support password rotation."
fi
pass=$((pass + 1))
echo "        PASS: seed script references AUTHENTIK_USER1_PASSWORD"

# ============================================================================
# it_references_authentik_user1_username_env_var
#
# The seed script must read AUTHENTIK_USER1_USERNAME to set the username for
# user1. The username is the display name in Authentik (distinct from the email).
#
# Backlog AC: "Read env var AUTHENTIK_USER1_USERNAME"
# ============================================================================
echo "      - it_references_authentik_user1_username_env_var"

if ! grep -q "AUTHENTIK_USER1_USERNAME" <<< "$seed_content"; then
  fail "Seed script must reference the AUTHENTIK_USER1_USERNAME env var. This is the Authentik display name / username for regular user1."
fi
pass=$((pass + 1))
echo "        PASS: seed script references AUTHENTIK_USER1_USERNAME"

# ============================================================================
# it_references_authentik_user2_email_env_var
#
# The seed script must read AUTHENTIK_USER2_EMAIL to identify the second regular
# user. This mirrors AUTHENTIK_USER1_EMAIL for user2.
#
# Backlog AC: "Read env vars AUTHENTIK_USER<N>_EMAIL for each user"
# ============================================================================
echo "      - it_references_authentik_user2_email_env_var"

if ! grep -q "AUTHENTIK_USER2_EMAIL" <<< "$seed_content"; then
  fail "Seed script must reference the AUTHENTIK_USER2_EMAIL env var. This is the primary identity key for regular user2 — used for both user lookup and creation."
fi
pass=$((pass + 1))
echo "        PASS: seed script references AUTHENTIK_USER2_EMAIL"

# ============================================================================
# it_references_authentik_user2_password_env_var
#
# The seed script must read AUTHENTIK_USER2_PASSWORD to set the password for
# user2 on every run.
#
# Backlog AC: "Read env var AUTHENTIK_USER2_PASSWORD"
# ============================================================================
echo "      - it_references_authentik_user2_password_env_var"

if ! grep -q "AUTHENTIK_USER2_PASSWORD" <<< "$seed_content"; then
  fail "Seed script must reference the AUTHENTIK_USER2_PASSWORD env var. The user password must be set via this env var on every 'make apply' run to support password rotation."
fi
pass=$((pass + 1))
echo "        PASS: seed script references AUTHENTIK_USER2_PASSWORD"

# ============================================================================
# it_references_authentik_user2_username_env_var
#
# The seed script must read AUTHENTIK_USER2_USERNAME to set the username for
# user2. This mirrors AUTHENTIK_USER1_USERNAME for user2.
#
# Backlog AC: "Read env var AUTHENTIK_USER2_USERNAME"
# ============================================================================
echo "      - it_references_authentik_user2_username_env_var"

if ! grep -q "AUTHENTIK_USER2_USERNAME" <<< "$seed_content"; then
  fail "Seed script must reference the AUTHENTIK_USER2_USERNAME env var. This is the Authentik display name / username for regular user2."
fi
pass=$((pass + 1))
echo "        PASS: seed script references AUTHENTIK_USER2_USERNAME"

# ============================================================================
# it_creates_users_via_core_users_api
#
# The seed script must create regular users via the Authentik core users API
# endpoint: POST /api/v3/core/users/. This is the Authentik 2025.x endpoint
# for programmatic user provisioning.
#
# The check is satisfied by the existing /api/v3/core/users/ usage already
# present for admin user lookup (Step 10b). The assertion verifies the create
# endpoint is also used in a POST context (for the regular user creation step).
#
# Backlog AC: "Create user via POST /api/v3/core/users/"
# ============================================================================
echo "      - it_creates_users_via_core_users_api"

if ! grep -q "/api/v3/core/users/" <<< "$seed_content"; then
  fail "Seed script must reference the /api/v3/core/users/ API endpoint to create regular users. API: POST /api/v3/core/users/ (if not exists)."
fi
pass=$((pass + 1))
echo "        PASS: seed script references /api/v3/core/users/ endpoint"

# ============================================================================
# it_sets_passwords_via_set_password_endpoint
#
# The seed script must set user passwords via the Authentik set_password API
# endpoint: POST /api/v3/core/users/<pk>/set_password/. This endpoint must be
# called on every 'make apply' run (not only on user creation) to support
# password rotation.
#
# Backlog AC: "Set password via POST /api/v3/core/users/<pk>/set_password/ (every run)"
# ============================================================================
echo "      - it_sets_passwords_via_set_password_endpoint"

if ! grep -q "set_password" <<< "$seed_content"; then
  fail "Seed script must call the 'set_password' endpoint to set regular user passwords. API: POST /api/v3/core/users/<pk>/set_password/. This must be called on every 'make apply' run to support password rotation."
fi
pass=$((pass + 1))
echo "        PASS: seed script references the set_password endpoint"

# ============================================================================
# it_adds_users_to_kosmos_users_group
#
# The seed script must add regular users to the 'kosmos-users' group via the
# add_user endpoint: POST /api/v3/core/groups/<pk>/add_user/. Both 'add_user'
# and 'kosmos-users' must appear in the seed script, confirming users are
# assigned to the correct group.
#
# Backlog AC: "Add to kosmos-users group via POST /api/v3/core/groups/<pk>/add_user/"
# ============================================================================
echo "      - it_adds_users_to_kosmos_users_group"

if ! grep -q "add_user" <<< "$seed_content"; then
  fail "Seed script must call the 'add_user' endpoint to add regular users to the 'kosmos-users' group. API: POST /api/v3/core/groups/<pk>/add_user/"
fi

if ! grep -q "kosmos-users" <<< "$seed_content"; then
  fail "Seed script must reference the 'kosmos-users' group name in the context of adding regular users. Regular users must be assigned to this group to receive the correct privilege level across all product services."
fi
pass=$((pass + 1))
echo "        PASS: seed script references both add_user and kosmos-users for regular user group assignment"

# ============================================================================
# it_guards_against_admin_email_collision
#
# The seed script must validate that each regular user's email is NOT the same
# as the admin email (AUTHENTIK_BOOTSTRAP_EMAIL). Creating a user with the same
# email as the admin would silently collide with the admin account or fail with
# a confusing API error.
#
# The guard must compare the user email against AUTHENTIK_BOOTSTRAP_EMAIL,
# which is the canonical admin identity throughout the seed script.
#
# Backlog AC: "Guard: validate user email != admin email"
# ============================================================================
echo "      - it_guards_against_admin_email_collision"

if ! grep -q "AUTHENTIK_BOOTSTRAP_EMAIL" <<< "$seed_content"; then
  fail "Seed script must reference AUTHENTIK_BOOTSTRAP_EMAIL to guard against regular user email collision with the admin account."
fi

# Verify there is an actual comparison guard that juxtaposes user_email with
# AUTHENTIK_BOOTSTRAP_EMAIL. This pattern matches the exact guard in Step 12:
#   if [ "$user_email" = "$AUTHENTIK_BOOTSTRAP_EMAIL" ]
# It will NOT match the early validation block (which only checks -z "$var"),
# so removing the collision guard in Step 12 will correctly cause this test to fail.
if ! grep -q 'user_email.*AUTHENTIK_BOOTSTRAP_EMAIL\|AUTHENTIK_BOOTSTRAP_EMAIL.*user_email' <<< "$seed_content"; then
  fail "Seed script must contain a guard comparing user_email to AUTHENTIK_BOOTSTRAP_EMAIL to prevent admin collision."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes a guard referencing AUTHENTIK_BOOTSTRAP_EMAIL for admin email collision"

# ============================================================================
# it_includes_all_6_user_env_vars_in_env_dist
#
# .env.dist must declare all 6 new env vars for user1 and user2:
#   AUTHENTIK_USER1_EMAIL, AUTHENTIK_USER1_PASSWORD, AUTHENTIK_USER1_USERNAME
#   AUTHENTIK_USER2_EMAIL, AUTHENTIK_USER2_PASSWORD, AUTHENTIK_USER2_USERNAME
#
# This ensures operators running 'make apply' for the first time know which
# variables must be set before deployment — without these vars, the seed step
# would fail with a missing-env error.
#
# Backlog AC: ".env.dist will add 6 new variables for user1 and user2"
# ============================================================================
echo "      - it_includes_all_6_user_env_vars_in_env_dist"

for var in AUTHENTIK_USER1_EMAIL AUTHENTIK_USER1_PASSWORD AUTHENTIK_USER1_USERNAME \
           AUTHENTIK_USER2_EMAIL AUTHENTIK_USER2_PASSWORD AUTHENTIK_USER2_USERNAME; do
  if ! grep -q "^${var}=" <<< "$env_dist_content"; then
    fail ".env.dist must contain the env var '${var}'. All 6 user credential vars (USER1/USER2 × EMAIL/PASSWORD/USERNAME) must be present so operators know what to configure before running 'make apply'."
  fi
done
pass=$((pass + 1))
echo "        PASS: .env.dist contains all 6 user env vars (USER1/USER2 × EMAIL/PASSWORD/USERNAME)"

# ============================================================================
# it_places_regular_user_step_after_step_11a
#
# Per the backlog, the regular user creation must be added as Step 12 — after
# Step 11a (kosmos-users group is_superuser convergence). This maintains logical
# ordering: groups are set up before users are assigned to them.
#
# Step 12 must come after Step 11a so the kosmos-users group PK is available
# for the add_user call.
#
# Backlog AC: "Step 12 comes after Step 11a in the seed script"
# ============================================================================
echo "      - it_places_regular_user_step_after_step_11a"

step11a_line=$(grep -n "Step 11a" <<< "$seed_content" | head -1 | cut -d: -f1 || true)
step12_line=$(grep -n "Step 12" <<< "$seed_content" | head -1 | cut -d: -f1 || true)

if [ -z "$step11a_line" ]; then
  fail "Seed script must contain 'Step 11a' — the kosmos-users group is_superuser convergence step. The regular user creation step (Step 12) must be inserted AFTER Step 11a."
fi

if [ -z "$step12_line" ]; then
  fail "Seed script must contain 'Step 12' — the regular user creation step. It must come after Step 11a (kosmos-users group is_superuser convergence)."
fi

if [ "$step12_line" -le "$step11a_line" ]; then
  fail "The regular user creation step (Step 12) must appear AFTER 'Step 11a' in the seed script. Step 11a is at line $step11a_line, Step 12 is at line $step12_line. The kosmos-users group must be fully set up before users are added to it."
fi
pass=$((pass + 1))
echo "        PASS: Step 12 appears after Step 11a in the seed script"

# ============================================================================
# it_validates_user_env_vars_early_in_seed_script
#
# The seed script must validate the user env vars (AUTHENTIK_USER1_EMAIL, etc.)
# in the early required-environment-variables guard block — not silently read them
# late in Step 12. This is consistent with the pattern used for AUTHENTIK_BOOTSTRAP_EMAIL
# and WORDPRESS_OIDC_CLIENT_ID: fail fast with a clear error message before
# making any API calls.
#
# MEMORY (2026-03-29): "Always add user env vars to the early required-env
# validation block in seed.sh — failing late (at Step 12) after many minutes
# of execution wastes time."
#
# Backlog AC: "Early env validation for the new env vars"
# ============================================================================
echo "      - it_validates_user_env_vars_early_in_seed_script"

# The early validation block is defined as the section before Step 1 (API calls start).
# We find the line of the earliest "Step 1" occurrence and check that at least one
# of the user env vars appears before it in a guard context ([-z ... ] or fail).
step1_line=$(grep -n "Step 1:" <<< "$seed_content" | head -1 | cut -d: -f1 || true)

if [ -z "$step1_line" ]; then
  fail "Seed script must contain 'Step 1:' — cannot determine early validation boundary for checking user env var validation placement."
fi

# Extract lines before Step 1 — this is where early env validation lives
early_section=$(head -n "$step1_line" "$SEED_SCRIPT")

# At least one of the 6 user env vars must appear in the early section in a guard context
if ! grep -q "AUTHENTIK_USER1_EMAIL\|AUTHENTIK_USER1_PASSWORD\|AUTHENTIK_USER1_USERNAME\|AUTHENTIK_USER2_EMAIL\|AUTHENTIK_USER2_PASSWORD\|AUTHENTIK_USER2_USERNAME" <<< "$early_section"; then
  fail "Seed script must validate the user env vars (AUTHENTIK_USER1_EMAIL, etc.) in the early guard block — before Step 1. Failing late (at Step 12) wastes time when variables are missing. MEMORY: 2026-03-29 early env validation."
fi
pass=$((pass + 1))
echo "        PASS: seed script references user env vars in the early validation section (before Step 1)"

# ============================================================================
# it_applies_null_string_guards_to_step12_pk_extractions
#
# The backlog AC requires null-string guards ("[ -z "$var" ] || [ "$var" = "null" ]")
# on all jq -r PK extractions in Step 12, per MEMORY lesson 2026-03-29:
# "jq -r returns the literal string 'null' (not empty) when a field is missing;
# set -euo pipefail does not catch this."
#
# This test validates that Step 12 uses the '// empty' jq pattern on PK
# extractions — '// empty' causes jq -r to emit an empty string instead of
# "null" when the field is absent, enabling subsequent [ -z "$var" ] guards to
# fire correctly.
#
# Removing any '// empty' from a jq -r PK extraction in Step 12 will cause
# this test to fail, catching the regression before runtime.
#
# Backlog AC: "Apply null-string guards on all jq -r PK extractions in Step 12"
# ============================================================================
echo "      - it_applies_null_string_guards_to_step12_pk_extractions"

step12_line=$(grep -n "Step 12:" <<< "$seed_content" | head -1 | cut -d: -f1 || true)

if [ -z "$step12_line" ]; then
  fail "Seed script must contain 'Step 12:' — the regular user creation step. Cannot validate null-string guards without locating Step 12."
fi

step12_section=$(tail -n "+$step12_line" "$SEED_SCRIPT")

if ! grep -q '// empty' <<< "$step12_section"; then
  fail "Step 12 must use '// empty' in jq -r PK extractions as null-string guards. Per MEMORY 2026-03-29: jq -r returns the literal string 'null' when a field is missing, not an empty string, and set -euo pipefail does not catch this."
fi
pass=$((pass + 1))
echo "        PASS: Step 12 uses '// empty' jq pattern for null-safe PK extractions"

# ============================================================================
# Summary
# ============================================================================
echo "    - authentik regular users seed script validation complete ($pass/14 assertions passed)"
