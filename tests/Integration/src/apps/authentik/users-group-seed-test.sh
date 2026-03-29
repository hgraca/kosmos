#!/usr/bin/env bash
# Validates that the Authentik seed script contains the correct group creation
# and convergence logic for the 'kosmos-users' platform regular-user group.
#
# This is a structure/contract test — it validates the seed script content without
# running the k8s cluster or calling the Authentik API.
#
# Context: PDR-2026-03-29 — Platform User Role (Task 1)
# Epic: platform-user-role

set -euo pipefail

fail() {
  echo "AUTHENTIK USERS GROUP SEED TEST FAILED: $1" >&2
  exit 1
}

pass=0

echo "    - validating authentik seed script users group (kosmos-users) creation and convergence"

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
# it_references_kosmos_users_group_name
#
# The seed script must reference the 'kosmos-users' group by name. This is the
# canonical regular-user group for the Kosmos platform — all non-admin users
# receive this group membership to access product services at the lowest
# privilege level.
#
# Backlog AC: "creates a group named 'kosmos-users'"
# ============================================================================
echo "      - it_references_kosmos_users_group_name"

if ! grep -q "kosmos-users" <<< "$seed_content"; then
  fail "Seed script must reference the group name 'kosmos-users' — this is the platform regular-user group for the Kosmos stack"
fi
pass=$((pass + 1))
echo "        PASS: seed script references group name 'kosmos-users'"

# ============================================================================
# it_creates_kosmos_users_group_with_is_superuser_false
#
# The 'kosmos-users' group must be created with is_superuser: false. This is the
# opposite of the 'kosmos-admins' group and is intentional — regular users must
# NOT have Authentik superuser access.
#
# NOTE: is_superuser: false is intentional for this group. It must NEVER be
# changed to true. Any user added to kosmos-users via the Authentik UI will
# receive regular user privileges only.
#
# Backlog AC: "group is created with is_superuser: false (NOT true)"
# ============================================================================
echo "      - it_creates_kosmos_users_group_with_is_superuser_false"

if ! grep -q '"is_superuser".*false\|is_superuser.*false\|is_superuser: false\|is_superuser.*False' <<< "$seed_content"; then
  fail "Seed script must set 'is_superuser: false' on the 'kosmos-users' group. This field must be included in the group creation payload as false — and a convergence PATCH step must keep it false on every run. The value must be false (NOT true) to prevent regular users from gaining Authentik admin access."
fi
pass=$((pass + 1))
echo "        PASS: seed script references is_superuser: false for kosmos-users group"

# ============================================================================
# it_uses_exact_name_filter_for_kosmos_users_group_lookup
#
# The group lookup must use an exact name filter (?name=kosmos-users) to
# avoid false positives from broad text searches. This is consistent with the
# existing 'kosmos-admins' group lookup pattern (?name=kosmos-admins).
#
# Using ?search= would risk false positives (e.g., finding 'kosmos-users-extra').
#
# Backlog AC: "group creation is idempotent — skip if already exists"
# ============================================================================
echo "      - it_uses_exact_name_filter_for_kosmos_users_group_lookup"

if ! grep -q "?name=kosmos-users\|name=kosmos-users" <<< "$seed_content"; then
  fail "Seed script must look up the 'kosmos-users' group using an exact name filter: ?name=kosmos-users (NOT ?search= — that is a broad text search with false-positive risk). This is the idempotency guard: GET-check-then-POST."
fi
pass=$((pass + 1))
echo "        PASS: seed script uses exact name filter ?name=kosmos-users for idempotent group lookup"

# ============================================================================
# it_does_not_use_search_filter_for_kosmos_users_group_lookup
#
# The group lookup must NOT use a broad ?search= query parameter — this risks
# false positives. Exact match filter ?name=kosmos-users is required.
#
# Backlog AC: "idempotency check uses exact name filter (not ?search=)"
# ============================================================================
echo "      - it_does_not_use_search_filter_for_kosmos_users_group_lookup"

if grep -q "?search=kosmos-users\|search=kosmos-users" <<< "$seed_content"; then
  fail "Seed script must NOT use '?search=kosmos-users' — broad text search may return false positives. Use exact match filter '?name=kosmos-users' instead."
fi
pass=$((pass + 1))
echo "        PASS: seed script does not use ?search= for kosmos-users group lookup"

# ============================================================================
# it_has_convergence_patch_for_is_superuser_false_on_kosmos_users
#
# The is_superuser field must converge on every run, not only on group creation.
# If is_superuser is manually changed to true in the Authentik admin UI, the
# next 'make apply' must restore it to false.
#
# This follows the same pattern as Step 10a (is_superuser convergence for
# kosmos-admins): read current value → compare → PATCH if differs.
#
# We specifically require 'current_users_is_superuser' — the variable defined
# in Step 11a — to be present. The Step 10a variable 'current_is_superuser'
# must NOT be used as a proxy: it matches Step 10a content, not Step 11a,
# so a missing Step 11a would still pass if we only checked for that term.
#
# Backlog AC: "convergence PATCH step ensures is_superuser remains false on every run (Step 11a)"
# ============================================================================
echo "      - it_has_convergence_patch_for_is_superuser_false_on_kosmos_users"

# Primary: verify the Step 11a-specific variable is defined. This variable is
# distinct from Step 10a's 'current_is_superuser' — if Step 11a is removed, this
# check will catch the missing convergence step.
if ! grep -q "current_users_is_superuser" <<< "$seed_content"; then
  fail "Seed script must define 'current_users_is_superuser' for the Step 11a convergence check. This variable reads the current is_superuser value from the 'kosmos-users' group before deciding whether to PATCH. Without this, a manual UI change to is_superuser=true persists across 'make apply' runs."
fi
# Secondary: also confirm a PATCH operation targets is_superuser in the users context
if ! grep -q "users_patch_payload\|users_patch_response" <<< "$seed_content"; then
  fail "Seed script must include a PATCH payload and response for the 'kosmos-users' is_superuser convergence (Step 11a). Expected variables: users_patch_payload, users_patch_response."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes is_superuser convergence PATCH pattern (current_users_is_superuser)"

# ============================================================================
# it_does_not_set_is_superuser_true_for_kosmos_users_group
#
# The 'kosmos-users' group creation payload (Step 11) must set is_superuser to
# false — NEVER true. A copy-paste error from the 'kosmos-admins' block could
# silently introduce is_superuser: true here, granting Authentik admin access
# to all regular users.
#
# We extract the lines between 'Step 11:' and 'Step 11a:' (the group creation
# block only) and check that no 'is_superuser.*true' appears within that range.
#
# ARCH §4.1 recommendation: explicitly assert absence of is_superuser: true
# in the kosmos-users payload context.
# ============================================================================
echo "      - it_does_not_set_is_superuser_true_for_kosmos_users_group"

# Extract content between "Step 11:" and "Step 11a:" (the group creation block),
# then strip comment lines before checking — comments may legitimately mention
# 'is_superuser: true' in contrast with the kosmos-admins group description.
step11_section=$(awk '/Step 11:/{found=1} /Step 11a:/{found=0} found{print}' "$SEED_SCRIPT")

if [ -z "$step11_section" ]; then
  fail "Could not extract Step 11 section from seed script (between 'Step 11:' and 'Step 11a:'). Cannot verify is_superuser value for kosmos-users group creation."
fi

# Remove comment lines (lines whose first non-whitespace char is '#') before checking
step11_code=$(echo "$step11_section" | grep -v '^\s*#')

if echo "$step11_code" | grep -q '"is_superuser".*true\|is_superuser.*true\|is_superuser.*True'; then
  fail "kosmos-users group payload (Step 11) must NOT set is_superuser to true — this would grant Authentik admin access to all regular users. Check for a copy-paste error from the kosmos-admins block."
fi
pass=$((pass + 1))
echo "        PASS: kosmos-users group creation payload does not contain is_superuser: true"

# ============================================================================
# it_places_kosmos_users_step_after_step_10c
#
# Per the backlog, the 'kosmos-users' group creation must be added as Step 11 —
# after Step 10c (admin user group assignment). This maintains logical ordering:
# flow → provider → application → provider patches → admin group → users group.
#
# Backlog AC: "Step 11 comes after Step 10c (admin user group assignment)"
# ============================================================================
echo "      - it_places_kosmos_users_step_after_step_10c"

step10c_line=$(grep -n "Step 10c\|10c" <<< "$seed_content" | head -1 | cut -d: -f1 || true)
step11_line=$(grep -n "Step 11\|kosmos-users" <<< "$seed_content" | head -1 | cut -d: -f1 || true)

if [ -z "$step10c_line" ]; then
  fail "Seed script must contain 'Step 10c' — the admin user group assignment step. The kosmos-users group step (Step 11) must be inserted AFTER Step 10c."
fi

if [ -z "$step11_line" ]; then
  fail "Seed script must contain Step 11 or the kosmos-users group step after Step 10c"
fi

if [ "$step11_line" -le "$step10c_line" ]; then
  fail "The 'kosmos-users' group step (Step 11) must appear AFTER 'Step 10c' in the seed script. Step 10c is at line $step10c_line, users group step is at line $step11_line. Ordering: flow → provider → application → patches → admin group → users group."
fi
pass=$((pass + 1))
echo "        PASS: kosmos-users group step appears after Step 10c in the seed script"

# ============================================================================
# it_has_null_string_guard_after_kosmos_users_group_pk_extraction
#
# After extracting the kosmos-users group PK from the API response via jq -r,
# the script must guard against both empty string ('') and the literal string
# "null" that jq -r produces when the JSON field is missing or null.
#
# MEMORY (2026-03-29): "always add null-string guards ([ -z "$var" ] || [ "$var" = "null" ])
# after jq -r extractions — jq returns the literal string 'null', not empty, when
# a field is missing, and set -euo pipefail does not catch this."
#
# Backlog AC: "null-string guards used on group PK extraction"
# ============================================================================
echo "      - it_has_null_string_guard_after_kosmos_users_group_pk_extraction"

if ! grep -q '"null"\|= "null"\|= null' <<< "$seed_content"; then
  fail "Seed script must guard against the literal string 'null' returned by 'jq -r' when a JSON field is missing (e.g., [ -z \"\$group_pk\" ] || [ \"\$group_pk\" = \"null\" ]). Omitting this guard causes silent failures when jq finds no matching field. MEMORY: 2026-03-29 null-string guards."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes null-string guards ('null' literal check)"

# ============================================================================
# it_step_11a_uses_plain_jq_for_is_superuser_boolean_extraction
#
# The convergence check in Step 11a reads is_superuser via jq. The jq
# alternative operator '//' treats false as falsy (same as null), so
# '.is_superuser // empty' returns empty string when is_superuser is false.
# This breaks the convergence guard: the condition '[ "$current_users_is_superuser"
# = "false" ]' would be comparing "" to "false" (mismatch) and always trigger
# a PATCH — silently looping on every run instead of detecting that the value
# is already correct.
#
# The correct extraction is plain '.is_superuser' (no // empty) which returns
# the literal string "true" or "false" as expected by the convergence check.
#
# This assertion verifies that '.is_superuser // empty' does NOT appear in
# the Step 11a section of the seed script.
#
# Bug reference: jq '//' treats false as falsy — MEMORY 2026-03-29
# ============================================================================
echo "      - it_step_11a_uses_plain_jq_for_is_superuser_boolean_extraction"

# Extract the Step 11a section (between "Step 11a:" and "Step 12:")
step11a_section=$(awk '/Step 11a:/{found=1} /Step 12:/{found=0} found{print}' "$SEED_SCRIPT")

if [ -z "$step11a_section" ]; then
  fail "Could not extract Step 11a section from seed script (between 'Step 11a:' and 'Step 12:'). Cannot verify is_superuser jq extraction method."
fi

if echo "$step11a_section" | grep -q 'is_superuser // empty\|is_superuser.*//.*empty'; then
  fail "Step 11a must NOT use '.is_superuser // empty' for boolean extraction. The jq '//' alternative operator treats false as falsy (same as null), returning empty string when is_superuser=false. This breaks the convergence check — the guard '[ \"\$current_users_is_superuser\" = \"false\" ]' compares empty string to \"false\" (mismatch) and always triggers a PATCH. Use plain '.is_superuser' instead."
fi
pass=$((pass + 1))
echo "        PASS: Step 11a uses plain jq '.is_superuser' extraction (no // empty)"

# ============================================================================
# Summary
# ============================================================================
echo "    - authentik users group seed script validation complete ($pass/9 assertions passed)"
