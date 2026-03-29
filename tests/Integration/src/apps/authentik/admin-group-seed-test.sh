#!/usr/bin/env bash
# Validates that the Authentik seed script contains the correct group creation
# and user assignment logic for the 'kosmos-admins' platform admin group.
#
# This is a structure/contract test — it validates the seed script content without
# running the k8s cluster or calling the Authentik API.
#
# Context: ARCH-2026-03-29-001 — Platform Admin Superuser (Task 1)
# Epic: admin-superuser-role

set -euo pipefail

fail() {
  echo "AUTHENTIK ADMIN GROUP SEED TEST FAILED: $1" >&2
  exit 1
}

pass=0

echo "    - validating authentik seed script admin group (kosmos-admins) creation and user assignment"

SEED_SCRIPT="src/apps/authentik/scripts/seed.sh"

# ============================================================================
# Pre-condition: seed script must exist and be executable
# ============================================================================
if [ ! -f "$SEED_SCRIPT" ]; then
  fail "Authentik seed script does not exist: $SEED_SCRIPT"
fi

if [ ! -x "$SEED_SCRIPT" ]; then
  fail "Authentik seed script is not executable: $SEED_SCRIPT"
fi

seed_content=$(cat "$SEED_SCRIPT")

# ============================================================================
# it_creates_kosmos_admins_group_via_groups_api
#
# The seed script must create the 'kosmos-admins' group via the Authentik
# core groups API endpoint. This is the canonical admin group for the Kosmos
# platform — all members receive full admin access across all applications.
#
# API endpoint: POST /api/v3/core/groups/
# Backlog AC: "creates a group named 'kosmos-admins'"
# ============================================================================
echo "      - it_creates_kosmos_admins_group_via_groups_api"

if ! grep -q "/api/v3/core/groups/" <<< "$seed_content"; then
  fail "Seed script must reference the core groups API endpoint: /api/v3/core/groups/ to create the 'kosmos-admins' group"
fi
pass=$((pass + 1))
echo "        PASS: seed script references /api/v3/core/groups/"

if ! grep -q "kosmos-admins" <<< "$seed_content"; then
  fail "Seed script must reference the group name 'kosmos-admins' — this is the platform admin group for the Kosmos stack"
fi
pass=$((pass + 1))
echo "        PASS: seed script references group name 'kosmos-admins'"

# ============================================================================
# it_marks_kosmos_admins_group_as_superuser
#
# The 'kosmos-admins' group must be marked as a superuser group in Authentik
# (is_superuser: true). This grants Authentik superuser access to all members.
# NOTE: is_superuser: true is intentional for the admin group — it grants full
# Authentik admin access. Any user added to kosmos-admins via the Authentik UI
# will receive full Authentik admin privileges. This is by design.
#
# Backlog AC: "group is marked as a superuser group (is_superuser: true)"
# ============================================================================
echo "      - it_marks_kosmos_admins_group_as_superuser"

if ! grep -q "is_superuser" <<< "$seed_content"; then
  fail "Seed script must set 'is_superuser' on the 'kosmos-admins' group. This field must be included in the group creation payload (true) — and a convergence PATCH step must keep it true on every run."
fi
pass=$((pass + 1))
echo "        PASS: seed script references is_superuser"

# ============================================================================
# it_has_convergence_patch_for_is_superuser
#
# The is_superuser field must converge on every run, not only on group creation.
# If is_superuser is manually changed to false in the Authentik admin UI, the
# next 'make apply' must restore it to true.
#
# This follows the same pattern as Step 8 (issuer_mode convergence) and Step 8b
# (invalidation_flow convergence): read current value → compare → PATCH if differs.
#
# The convergence guard variable (e.g. current_is_superuser) distinguishes the
# convergence step from the creation payload's is_superuser field.
#
# Backlog AC: "convergence PATCH step ensures is_superuser is set to true on every run"
# ============================================================================
echo "      - it_has_convergence_patch_for_is_superuser"

if ! grep -q "current_is_superuser\|is_superuser.*true\|is_superuser.*PATCH\|PATCH.*is_superuser" <<< "$seed_content"; then
  fail "Seed script must include a convergence guard for the 'is_superuser' field on the 'kosmos-admins' group. Read the current value from the group detail and PATCH to 'true' if it differs (same pattern as Step 8 issuer_mode convergence). Without this, a manual UI change to is_superuser=false persists across 'make apply' runs."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes is_superuser convergence check"

# ============================================================================
# it_checks_is_superuser_equals_true_in_convergence_guard
#
# The convergence guard must specifically check for 'true' (boolean) not any
# arbitrary value. Checking 'current_is_superuser = "true"' or equivalent
# ensures the PATCH is triggered when the field is false or null.
# ============================================================================
echo "      - it_checks_is_superuser_equals_true_in_convergence_guard"

if ! grep -q '"is_superuser".*true\|is_superuser.*true' <<< "$seed_content"; then
  fail "Seed script must include 'is_superuser: true' (or '\"is_superuser\": true') both in the creation payload and in the convergence PATCH payload — the group must always be a superuser group"
fi
pass=$((pass + 1))
echo "        PASS: seed script uses is_superuser: true in group payload"

# ============================================================================
# it_looks_up_admin_user_via_bootstrap_email
#
# The admin user must be identified by AUTHENTIK_BOOTSTRAP_EMAIL — the same
# env var used for the Authentik bootstrap admin. This avoids hardcoding the
# admin username and keeps the user lookup portable across environments.
#
# API endpoint: GET /api/v3/core/users/?email=<AUTHENTIK_BOOTSTRAP_EMAIL>
#
# Backlog AC: "bootstrap admin user identified by AUTHENTIK_BOOTSTRAP_EMAIL"
# ============================================================================
echo "      - it_looks_up_admin_user_via_bootstrap_email"

if ! grep -q "AUTHENTIK_BOOTSTRAP_EMAIL" <<< "$seed_content"; then
  fail "Seed script must use AUTHENTIK_BOOTSTRAP_EMAIL to identify the admin user for group membership. This env var is already available in the seed environment and is the canonical admin identity."
fi
pass=$((pass + 1))
echo "        PASS: seed script references AUTHENTIK_BOOTSTRAP_EMAIL for user lookup"

# ============================================================================
# it_queries_core_users_api_with_email_filter
#
# The user lookup must query /api/v3/core/users/ with an email filter.
# This is the Authentik 2025.x way to look up a user by email address.
# Using a broad search (?search=) would risk false positives on email domains.
#
# API endpoint: GET /api/v3/core/users/?email=<email>
# ============================================================================
echo "      - it_queries_core_users_api_with_email_filter"

if ! grep -q "/api/v3/core/users/" <<< "$seed_content"; then
  fail "Seed script must query /api/v3/core/users/ to look up the bootstrap admin user. This is the Authentik 2025.x endpoint for user lookup."
fi
pass=$((pass + 1))
echo "        PASS: seed script references /api/v3/core/users/ for user lookup"

# ============================================================================
# it_adds_user_to_group_via_add_user_endpoint
#
# The admin user must be added to the 'kosmos-admins' group via the
# /api/v3/core/groups/<pk>/add_user/ endpoint. This is the Authentik 2025.x
# API for group membership management.
#
# API endpoint: POST /api/v3/core/groups/<pk>/add_user/
#
# Backlog AC: "admin user is added to the kosmos-admins group (idempotent)"
# ============================================================================
echo "      - it_adds_user_to_group_via_add_user_endpoint"

if ! grep -q "add_user" <<< "$seed_content"; then
  fail "Seed script must call the 'add_user' endpoint to add the bootstrap admin user to the 'kosmos-admins' group. API: POST /api/v3/core/groups/<pk>/add_user/"
fi
pass=$((pass + 1))
echo "        PASS: seed script references the add_user endpoint"

# ============================================================================
# it_uses_group_name_filter_for_idempotent_lookup
#
# The group lookup must use an exact name filter (?name=kosmos-admins) to
# avoid false positives from broad text searches. This is consistent with the
# existing provider lookup (?name=wordpress) pattern in the seed script.
#
# Backlog AC: "group creation is idempotent — skip if already exists"
# ============================================================================
echo "      - it_uses_group_name_filter_for_idempotent_lookup"

if ! grep -q "?name=kosmos-admins\|name=kosmos-admins" <<< "$seed_content"; then
  fail "Seed script must look up the 'kosmos-admins' group using an exact name filter: ?name=kosmos-admins (NOT ?search= — that is a broad text search with false-positive risk). This is the idempotency guard: GET-check-then-POST."
fi
pass=$((pass + 1))
echo "        PASS: seed script uses exact name filter ?name=kosmos-admins for idempotent group lookup"

# ============================================================================
# it_checks_membership_before_adding_user_to_group
#
# Before calling add_user, the seed script must check if the user is already
# in the group. The add_user endpoint is idempotent in Authentik 2025.x (re-adding
# an existing member is a no-op), but an explicit check produces clearer log
# output and avoids unnecessary API calls on every 'make apply' run.
#
# The membership check can be done by inspecting the 'users' array in the group
# detail response (GET /api/v3/core/groups/<pk>/).
#
# Backlog AC: "check membership before calling add_user (idempotent)"
# ============================================================================
echo "      - it_checks_membership_before_adding_user_to_group"

if ! grep -q "users.*admin_user_pk\|admin_user_pk.*users\|already.*member\|member.*already\|users.*user_pk\|user_pk.*users" <<< "$seed_content"; then
  fail "Seed script must check if the admin user is already a member of the 'kosmos-admins' group before calling add_user. Inspect the 'users' array in the group detail response. This avoids unnecessary API calls on every 'make apply' run."
fi
pass=$((pass + 1))
echo "        PASS: seed script checks group membership before calling add_user"

# ============================================================================
# it_has_retry_loop_for_user_lookup
#
# The bootstrap admin user may not yet be created when this step runs — Authentik
# may bootstrap the user asynchronously. A retry loop (30 seconds, 3-second
# intervals) ensures the user lookup succeeds even on first deployment.
#
# Backlog AC: "user lookup includes a retry loop (30 seconds, 3-second intervals)"
# ============================================================================
echo "      - it_has_retry_loop_for_user_lookup"

if ! grep -q "seq.*10\|seq.*30\|sleep 3\|retry.*user\|user.*retry\|for i in.*user" <<< "$seed_content"; then
  fail "Seed script must include a retry loop for the admin user lookup in the group step. The bootstrap user may not yet exist when this step runs (Authentik bootstraps users asynchronously). Use a 30-second retry loop with 3-second sleep intervals."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes a retry loop for admin user lookup in the group step"

# ============================================================================
# it_has_null_string_guard_after_group_pk_extraction
#
# After extracting the group PK from the API response via jq -r, the script
# must guard against both empty string ('') and the literal string "null" that
# jq -r produces when the JSON field is missing or null. The guard must check
# both conditions: [ -z "$var" ] || [ "$var" = "null" ]
#
# MEMORY (2026-03-29): "always check for both empty string and literal 'null'"
# Backlog AC: "null-string guards used after all jq -r extractions"
# ============================================================================
echo "      - it_has_null_string_guard_after_group_pk_extraction"

# Verify at least one null-guard pattern exists in the group step.
# The pattern covers: [ -z "$group_pk" ] || [ "$group_pk" = "null" ]
# or similar variable names (group_pk, kosmos_admins_pk, admin_group_pk, etc.)
if ! grep -q '"null"\|= "null"\|= null' <<< "$seed_content"; then
  fail "Seed script must guard against the literal string 'null' returned by 'jq -r' when a JSON field is missing (e.g., [ -z \"\$group_pk\" ] || [ \"\$group_pk\" = \"null\" ]). Omitting this guard causes silent failures when jq finds no matching field. MEMORY: 2026-03-29 null-string guards."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes null-string guards ('null' literal check)"

# ============================================================================
# it_has_null_string_guard_after_admin_user_pk_extraction
#
# After extracting the admin user PK from the users API response via jq -r,
# the script must also guard against empty string and literal "null".
# This is a separate guard from the group PK guard — both must be present.
#
# Without this guard, a failed user lookup would silently produce the string
# "null" as the user PK, causing add_user to call /api/v3/core/groups/<pk>/add_user/
# with {"pk": "null"} — a malformed payload that may or may not return an error.
# ============================================================================
echo "      - it_has_null_string_guard_after_admin_user_pk_extraction"

# Count occurrences of null-guard patterns — there must be at least 2 (for group PK and user PK)
null_guard_count=$(grep -c '"null"\|= "null"\|= null' <<< "$seed_content" || true)
if [ "$null_guard_count" -lt 2 ]; then
  fail "Seed script must have at least 2 null-string guards (one for group PK extraction, one for admin user PK extraction). Only found $null_guard_count occurrence(s). MEMORY: 2026-03-29 null-string guards."
fi
pass=$((pass + 1))
echo "        PASS: seed script has multiple null-string guards (covers both group PK and user PK extractions)"

# ============================================================================
# it_includes_superuser_comment_documenting_intentional_access
#
# The backlog requires a comment near the group creation documenting that
# is_superuser: true is intentional — any user added to kosmos-admins gets
# full Authentik admin access, not just WordPress admin.
# This prevents future developers from "fixing" it and inadvertently downgrading
# the admin user's Authentik access level.
#
# Backlog AC: "add a comment in the script documenting this"
# ============================================================================
echo "      - it_includes_superuser_comment_documenting_intentional_access"

if ! grep -q "superuser.*intentional\|intentional.*superuser\|kosmos-admins.*superuser\|superuser.*kosmos-admins\|is_superuser.*true.*intentional\|intentional.*is_superuser" <<< "$seed_content"; then
  fail "Seed script must include a comment near the 'kosmos-admins' group creation explaining that 'is_superuser: true' is intentional — any member of this group gets full Authentik admin access. This prevents accidental removal of this flag. Backlog AC: 'add a comment in the script documenting this'."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes comment documenting intentional is_superuser: true for kosmos-admins"

# ============================================================================
# it_places_group_step_after_step_9
#
# Per the backlog and ARCH-2026-03-29-001, the group creation must be added as
# Step 10 — after the existing Step 9 (post-logout redirect URIs), before the
# final success message. This maintains the logical flow:
# flow → provider → application → provider patches → group.
#
# Backlog AC: "Add as Step 10 in seed.sh, after the existing Step 9"
# ============================================================================
echo "      - it_places_group_step_after_step_9"

step9_line=$(grep -n "Step 9" <<< "$seed_content" | head -1 | cut -d: -f1 || true)
step10_line=$(grep -n "Step 10\|kosmos-admins" <<< "$seed_content" | head -1 | cut -d: -f1 || true)

if [ -z "$step9_line" ]; then
  fail "Seed script must contain 'Step 9' — the group step (Step 10) must be inserted AFTER Step 9 (post-logout redirect URIs)"
fi

if [ -z "$step10_line" ]; then
  fail "Seed script must contain Step 10 or the kosmos-admins group step after Step 9"
fi

if [ "$step10_line" -le "$step9_line" ]; then
  fail "The 'kosmos-admins' group step (Step 10) must appear AFTER 'Step 9' in the seed script. Step 9 is at line $step9_line, group step is at line $step10_line. Ordering: flow → provider → application → patches → group."
fi
pass=$((pass + 1))
echo "        PASS: kosmos-admins group step appears after Step 9 in the seed script"

# ============================================================================
# it_does_not_use_search_filter_for_group_lookup
#
# The group lookup must NOT use a broad ?search= query parameter — this risks
# false positives (e.g., finding 'kosmos-admins-extra' or similar groups).
# Exact match filter ?name=kosmos-admins is required.
#
# This is consistent with the existing check for provider and application lookups.
# ============================================================================
echo "      - it_does_not_use_search_filter_for_group_lookup"

if grep -q "?search=kosmos-admins\|search=kosmos-admins" <<< "$seed_content"; then
  fail "Seed script must NOT use '?search=kosmos-admins' — broad text search may return false positives. Use exact match filter '?name=kosmos-admins' instead."
fi
pass=$((pass + 1))
echo "        PASS: seed script does not use ?search= for kosmos-admins group lookup"

# ============================================================================
# it_step_10a_uses_plain_jq_for_is_superuser_boolean_extraction
#
# The convergence check in Step 10a reads is_superuser via jq. The jq
# alternative operator '//' treats false as falsy (same as null), so
# '.is_superuser // empty' returns empty string when is_superuser is false.
# This breaks the convergence guard: the condition '[ "$current_is_superuser"
# = "true" ]' would be comparing "" to "true" (mismatch) and always trigger
# a PATCH — silently looping on every run instead of detecting false→true.
#
# The correct extraction is plain '.is_superuser' (no // empty) which returns
# the literal string "true" or "false" as expected by the convergence check.
#
# This assertion verifies that '.is_superuser // empty' does NOT appear in
# the Step 10a section of the seed script.
#
# Bug reference: jq '//' treats false as falsy — MEMORY 2026-03-29
# ============================================================================
echo "      - it_step_10a_uses_plain_jq_for_is_superuser_boolean_extraction"

# Extract the Step 10a section (between "Step 10a:" and "Step 10b:")
step10a_section=$(awk '/Step 10a:/{found=1} /Step 10b:/{found=0} found{print}' "$SEED_SCRIPT")

if [ -z "$step10a_section" ]; then
  fail "Could not extract Step 10a section from seed script (between 'Step 10a:' and 'Step 10b:'). Cannot verify is_superuser jq extraction method."
fi

if echo "$step10a_section" | grep -q 'is_superuser // empty\|is_superuser.*//.*empty'; then
  fail "Step 10a must NOT use '.is_superuser // empty' for boolean extraction. The jq '//' alternative operator treats false as falsy (same as null), returning empty string when is_superuser=false. This breaks the convergence check. Use plain '.is_superuser' instead."
fi
pass=$((pass + 1))
echo "        PASS: Step 10a uses plain jq '.is_superuser' extraction (no // empty)"

# ============================================================================
# it_step_10b_retry_loop_suppresses_authentik_api_errors_with_or_true
#
# The retry loop in Step 10b calls authentik_api (which uses curl --fail-with-body).
# When the API returns an HTTP error (e.g., 5xx during initialization), curl
# exits with code 22. Without '|| true', set -euo pipefail at the top of the
# script immediately aborts — the retry loop never gets a chance to iterate.
#
# The fix is to append '|| true' to the authentik_api call inside the retry
# loop so that curl failures don't abort the script, allowing the loop to
# continue retrying until the user becomes available.
#
# Bug reference: MEMORY 2026-03-29 — Authentik seed script post-bootstrap flow initialization
# ============================================================================
echo "      - it_step_10b_retry_loop_suppresses_authentik_api_errors_with_or_true"

step10b_section=$(awk '/Step 10b:/{found=1} /Step 10c:/{found=0} found{print}' "$SEED_SCRIPT")

if [ -z "$step10b_section" ]; then
  fail "Could not extract Step 10b section from seed script (between 'Step 10b:' and 'Step 10c:'). Cannot verify retry loop error suppression."
fi

if ! echo "$step10b_section" | grep -q 'authentik_api.*|| true\|authentik_api.*||true'; then
  fail "Step 10b retry loop must suppress authentik_api errors with '|| true'. Without it, curl --fail-with-body exits with code 22 on HTTP errors, and set -euo pipefail aborts the script before the retry loop can iterate. Fix: append '|| true' to the authentik_api call inside the retry loop."
fi

pass=$((pass + 1))
echo "        PASS: Step 10b retry loop suppresses authentik_api errors with || true"

# ============================================================================
# Summary
# ============================================================================
echo "    - authentik admin group seed script validation complete ($pass/18 assertions passed)"
