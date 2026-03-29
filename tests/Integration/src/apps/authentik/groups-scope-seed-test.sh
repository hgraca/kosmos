#!/usr/bin/env bash
# Validates that the Authentik seed script contains the correct logic for
# creating a custom 'groups' OIDC scope property mapping and converging it
# on every run.
#
# This is a structure/contract test — it validates the seed script content without
# running the k8s cluster or calling the Authentik API.
#
# Context: ARCH-2026-03-29-001 — Platform Admin Superuser (Task 2)
# Epic: admin-superuser-role

set -euo pipefail

fail() {
  echo "AUTHENTIK GROUPS SCOPE SEED TEST FAILED: $1" >&2
  exit 1
}

pass=0

echo "    - validating authentik seed script 'groups' OIDC scope property mapping"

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
# it_creates_groups_scope_mapping_via_scope_api
#
# The seed script must create a custom 'groups' scope property mapping via the
# Authentik scope mappings API endpoint. Authentik does NOT ship a built-in
# 'groups' scope — a custom one must be created.
#
# API endpoint: POST /api/v3/propertymappings/provider/scope/
# Backlog AC: "creates a custom groups scope property mapping via POST /api/v3/propertymappings/provider/scope/"
# ============================================================================
echo "      - it_creates_groups_scope_mapping_via_scope_api"

if ! grep -q "/api/v3/propertymappings/provider/scope/" <<< "$seed_content"; then
  fail "Seed script must reference the scope property mappings API endpoint: /api/v3/propertymappings/provider/scope/ to create the custom 'groups' scope"
fi
pass=$((pass + 1))
echo "        PASS: seed script references /api/v3/propertymappings/provider/scope/"

# ============================================================================
# it_uses_scope_name_groups
#
# The custom scope property mapping must use 'scope_name: groups' (or
# 'scope_name': 'groups' in JSON). Authentik does not require a prefix for
# custom scope names — 'groups' is valid directly.
#
# Backlog AC: "mapping uses scope_name of groups"
# ARCH note: Use 'groups' directly — NOT 'custom:groups'
# ============================================================================
echo "      - it_uses_scope_name_groups"

if ! grep -q 'scope_name.*groups\|"scope_name".*"groups"' <<< "$seed_content"; then
  fail "Seed script must set scope_name='groups' on the custom OIDC scope property mapping. Authentik does not require a prefix — use 'groups' directly (NOT 'custom:groups'). Backlog AC: 'mapping uses scope_name of groups'."
fi
pass=$((pass + 1))
echo "        PASS: seed script references scope_name='groups' for the custom scope mapping"

# ============================================================================
# it_uses_ak_groups_in_expression
#
# The scope mapping expression must use 'ak_groups' (or 'user.ak_groups') to
# retrieve the user's group memberships. The expression returns a dict with a
# 'groups' key containing group names — this becomes the 'groups' claim in the
# OIDC token.
#
# Expected expression pattern:
#   return {"groups": [group.name for group in user.ak_groups.all()]}
#
# Backlog AC: "mapping uses ak_groups in its expression"
# ============================================================================
echo "      - it_uses_ak_groups_in_expression"

if ! grep -q "ak_groups" <<< "$seed_content"; then
  fail "Seed script must use 'ak_groups' in the scope mapping expression. The expression must call 'user.ak_groups.all()' to return all groups the user belongs to as the 'groups' claim in the OIDC token. Backlog AC: 'mapping uses ak_groups in its expression'."
fi
pass=$((pass + 1))
echo "        PASS: seed script uses ak_groups in the scope mapping expression"

# ============================================================================
# it_creates_groups_scope_mapping_with_groups_claim_name
#
# The expression must return a dict with the key "groups" — this becomes the
# claim name in the OIDC token. WordPress will look for a 'groups' key in the
# token claims to determine group membership.
#
# Expected expression: return {"groups": ...}
# ============================================================================
echo "      - it_creates_groups_scope_mapping_with_groups_claim_name"

if ! grep -q '"groups".*group.name\|groups.*ak_groups\|ak_groups.*groups' <<< "$seed_content"; then
  fail "Seed script must include an expression that returns a dict with a 'groups' key containing group names. Pattern: return {\"groups\": [group.name for group in user.ak_groups.all()]}. This 'groups' key becomes the claim name in the OIDC token that WordPress reads to determine admin role."
fi
pass=$((pass + 1))
echo "        PASS: seed script expression returns a 'groups' claim from ak_groups"

# ============================================================================
# it_checks_for_existing_groups_mapping_before_creating
#
# Creation is idempotent: the seed script must check for an existing 'groups'
# scope mapping before attempting to create one. The check uses the
# ?scope_name=groups query parameter on the GET endpoint.
#
# API: GET /api/v3/propertymappings/provider/scope/?scope_name=groups
#
# Backlog AC: "creation is idempotent: checks for existing mapping via ?scope_name=groups before creating"
# ============================================================================
echo "      - it_checks_for_existing_groups_mapping_before_creating"

if ! grep -q "scope_name=groups" <<< "$seed_content"; then
  fail "Seed script must check for an existing 'groups' scope mapping before creating one, using the filter: GET /api/v3/propertymappings/provider/scope/?scope_name=groups. This is the idempotency guard for the custom scope mapping."
fi
pass=$((pass + 1))
echo "        PASS: seed script checks for existing 'groups' mapping via ?scope_name=groups"

# ============================================================================
# it_has_convergence_patch_for_groups_scope_expression
#
# The expression field on the groups scope mapping must converge on every run.
# If the expression is manually changed in the Authentik admin UI, the next
# 'make apply' must restore it to the desired value.
#
# This follows the same pattern as Step 8 (issuer_mode convergence) and Step 8b
# (invalidation_flow convergence): read current value → compare → PATCH if differs.
#
# Backlog AC: "a convergence step ensures the expression field is correct on every run (PATCH if it differs)"
# ============================================================================
echo "      - it_has_convergence_patch_for_groups_scope_expression"

if ! grep -q "current_expression\|expression.*PATCH\|PATCH.*expression\|expression.*differs\|expression.*differ" <<< "$seed_content"; then
  fail "Seed script must include a convergence guard for the 'expression' field on the groups scope mapping. Read the current expression from the mapping detail and PATCH if it differs from the desired value. Same pattern as Step 8 (issuer_mode) and Step 8b (invalidation_flow) convergence."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes expression convergence check for the groups scope mapping"

# ============================================================================
# it_appends_groups_scope_pk_to_scope_uuids
#
# After creating or finding the groups scope mapping, its PK must be appended
# to the $scope_uuids variable (which already contains openid, email, profile
# PKs from Step 3). The groups PK is appended so it is included in the
# property_mappings array when the provider is created in Step 5.
#
# Architecture guideline: append using jq:
#   scope_uuids=$(echo "$scope_uuids" | jq --arg gpk "$groups_scope_pk" '. + [$gpk]')
#
# Backlog AC: "the groups scope PK is appended to scope_uuids before provider creation"
# ============================================================================
echo "      - it_appends_groups_scope_pk_to_scope_uuids"

if ! grep -q "scope_uuids.*groups\|groups.*scope_uuids\|scope_uuids.*gpk\|gpk.*scope_uuids\|groups_scope_pk\|groups_scope.*pk\|scope.*groups.*pk" <<< "$seed_content"; then
  fail "Seed script must append the groups scope PK to the \$scope_uuids variable before provider creation in Step 5. The groups scope PK must be included in the property_mappings array when creating the WordPress OIDC provider. Example: scope_uuids=\$(echo \"\$scope_uuids\" | jq --arg gpk \"\$groups_scope_pk\" '. + [\$gpk]')"
fi
pass=$((pass + 1))
echo "        PASS: seed script appends groups scope PK to scope_uuids"

# ============================================================================
# it_has_step_8c_convergence_for_provider_property_mappings
#
# A convergence Step 8c must ensure the provider's property_mappings includes
# the groups scope PK on every run. This handles providers created before the
# groups scope existed — they will not have the groups scope in their
# property_mappings from the initial Step 5 creation.
#
# The convergence must PATCH the provider's property_mappings if the groups
# scope PK is not already present.
#
# Backlog AC: "a convergence Step 8c ensures the provider's property_mappings includes
# the groups scope PK on every run (PATCH if missing)"
# ============================================================================
echo "      - it_has_step_8c_convergence_for_provider_property_mappings"

if ! grep -q "Step 8c\|8c\|property_mappings.*groups\|groups.*property_mappings" <<< "$seed_content"; then
  fail "Seed script must include a convergence Step 8c that ensures the WordPress OIDC provider's 'property_mappings' includes the groups scope PK. This handles providers created before the groups scope existed. PATCH the provider if the groups scope PK is missing from property_mappings."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes Step 8c convergence for provider property_mappings"

# ============================================================================
# it_places_groups_scope_step_after_step_3_and_before_step_5
#
# Per the architecture guidelines (ARCH-2026-03-29-001 Task 2), the groups scope
# creation must be inserted as Step 3b — after the existing scope lookup in Step 3
# (which looks up openid, email, profile), and before provider creation in Step 5.
#
# The groups mapping is created AFTER Step 3 because it is a custom mapping that
# does not exist in the initial scope lookup — Step 3 finds the built-in scopes,
# Step 3b creates the custom 'groups' scope.
#
# Backlog AC: ordering — after step 3 scope lookup, before step 5 provider creation
# ============================================================================
echo "      - it_places_groups_scope_step_after_step_3_and_before_step_5"

step3_line=$(grep -n "Step 3" <<< "$seed_content" | head -1 | cut -d: -f1 || true)
groups_scope_line=$(grep -n "scope_name=groups\|groups.*scope\|Groups OIDC Scope\|Step 3b" <<< "$seed_content" | head -1 | cut -d: -f1 || true)
step5_line=$(grep -n "Step 5" <<< "$seed_content" | head -1 | cut -d: -f1 || true)

if [ -z "$step3_line" ]; then
  fail "Seed script must contain 'Step 3' (scope lookup) — the groups scope step must be inserted AFTER it"
fi

if [ -z "$groups_scope_line" ]; then
  fail "Seed script must contain the groups scope creation step (look for scope_name=groups, 'Groups OIDC Scope', or 'Step 3b')"
fi

if [ -z "$step5_line" ]; then
  fail "Seed script must contain 'Step 5' (provider creation) — the groups scope step must be inserted BEFORE it"
fi

if [ "$groups_scope_line" -le "$step3_line" ]; then
  fail "The groups scope creation step (line $groups_scope_line) must appear AFTER 'Step 3' (line $step3_line) in the seed script. Architecture: Step 3 looks up built-in scopes; Step 3b creates the custom groups scope."
fi

if [ "$groups_scope_line" -ge "$step5_line" ]; then
  fail "The groups scope creation step (line $groups_scope_line) must appear BEFORE 'Step 5' (provider creation, line $step5_line) in the seed script. The groups scope PK must be appended to scope_uuids before the provider is created."
fi
pass=$((pass + 1))
echo "        PASS: groups scope creation step appears after Step 3 and before Step 5"

# ============================================================================
# it_places_step_8c_after_step_8b
#
# The convergence Step 8c (property_mappings convergence) must be inserted
# after Step 8b (invalidation_flow convergence) and before Step 9. This
# maintains the ordering: provider creation (Step 5) → convergence patches
# (Steps 8, 8b, 8c) → redirect URIs (Step 9) → group (Step 10).
# ============================================================================
echo "      - it_places_step_8c_after_step_8b"

step8b_line=$(grep -n "Step 8b" <<< "$seed_content" | head -1 | cut -d: -f1 || true)
step8c_line=$(grep -n "Step 8c\|property_mappings.*groups\|groups.*property_mappings" <<< "$seed_content" | head -1 | cut -d: -f1 || true)

if [ -z "$step8b_line" ]; then
  fail "Seed script must contain 'Step 8b' (invalidation_flow convergence) — Step 8c must be inserted AFTER it"
fi

if [ -z "$step8c_line" ]; then
  fail "Seed script must contain Step 8c or a property_mappings convergence step for the groups scope"
fi

if [ "$step8c_line" -le "$step8b_line" ]; then
  fail "Step 8c (property_mappings groups convergence, line $step8c_line) must appear AFTER Step 8b (invalidation_flow convergence, line $step8b_line). Convergence patches ordering: Step 8 → Step 8b → Step 8c."
fi
pass=$((pass + 1))
echo "        PASS: Step 8c appears after Step 8b in the seed script"

# ============================================================================
# Summary
# ============================================================================
echo "    - authentik groups scope seed script validation complete ($pass/10 assertions passed)"
