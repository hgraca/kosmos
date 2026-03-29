#!/usr/bin/env bash
# Validates that the Authentik seed script contains the correct logout stage binding
# logic for the default-provider-invalidation-flow.
#
# This is a structure/contract test — it validates the seed script content without
# running the k8s cluster or calling the Authentik API.

set -euo pipefail

fail() {
  echo "AUTHENTIK SEED LOGOUT STAGE BINDING TEST FAILED: $1" >&2
  exit 1
}

pass=0

echo "    - validating authentik seed script logout stage binding logic"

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
# (a) Seed script references the user_logout stages API endpoint
#     Required to look up the built-in 'default-invalidation-logout' stage UUID
#     before creating a flow stage binding.
# ============================================================================
echo "      - (a) seed script references the user_logout stages API endpoint"
if ! grep -q "/api/v3/stages/user_logout/" <<< "$seed_content"; then
  fail "Seed script must reference the user_logout stages API endpoint: /api/v3/stages/user_logout/ — needed to look up the 'default-invalidation-logout' stage UUID"
fi
pass=$((pass + 1))
echo "        PASS: seed script references /api/v3/stages/user_logout/"

# ============================================================================
# (b) Seed script references the stage name 'default-invalidation-logout'
#     This is the built-in UserLogoutStage that performs the actual session
#     invalidation without presenting a confirmation screen.
# ============================================================================
echo "      - (b) seed script references stage name 'default-invalidation-logout'"
if ! grep -q "default-invalidation-logout" <<< "$seed_content"; then
  fail "Seed script must reference the stage name 'default-invalidation-logout' when looking up the built-in UserLogoutStage UUID via /api/v3/stages/user_logout/"
fi
pass=$((pass + 1))
echo "        PASS: seed script references 'default-invalidation-logout'"

# ============================================================================
# (c) Seed script references the flow bindings API endpoint
#     Required for both the idempotency GET check and the POST to create the binding.
# ============================================================================
echo "      - (c) seed script references the flow bindings API endpoint"
if ! grep -q "/api/v3/flows/bindings/" <<< "$seed_content"; then
  fail "Seed script must reference the flow bindings API endpoint: /api/v3/flows/bindings/ — needed to check for existing bindings and to create the stage binding"
fi
pass=$((pass + 1))
echo "        PASS: seed script references /api/v3/flows/bindings/"

# ============================================================================
# (d) Idempotency: seed script checks for existing bindings before creating
#     A GET to /api/v3/flows/bindings/ with 'target' and 'stage' query params
#     guards against duplicate bindings on repeated 'make apply' runs.
# ============================================================================
echo "      - (d) seed script checks for existing bindings before creating (idempotency)"
if ! grep -q "flows/bindings/.*target\|target.*flows/bindings/" <<< "$seed_content"; then
  fail "Seed script must check for an existing binding using a GET to /api/v3/flows/bindings/ with a 'target' query parameter — this guards against creating duplicate bindings on repeated 'make apply' runs"
fi
if ! grep -q "flows/bindings/.*stage\|stage.*flows/bindings/" <<< "$seed_content"; then
  fail "Seed script must check for an existing binding using a GET to /api/v3/flows/bindings/ with a 'stage' query parameter — querying by both target and stage uniquely identifies the binding to prevent duplication"
fi
pass=$((pass + 1))
echo "        PASS: seed script checks for existing bindings (target + stage query params)"

# ============================================================================
# (e) Seed script creates a binding with 'order' (binding priority)
#     The 'order' field is required by the Authentik API when creating a
#     flow stage binding; it determines the execution order of stages in the flow.
# ============================================================================
echo "      - (e) seed script creates a binding with 'order' field"
if ! grep -q '"order"' <<< "$seed_content"; then
  fail "Seed script must include 'order' when creating the flow stage binding via POST /api/v3/flows/bindings/ — the 'order' field sets the binding priority and is required by the Authentik API"
fi
pass=$((pass + 1))
echo "        PASS: seed script creates binding with 'order' field"

# ============================================================================
# Summary
# ============================================================================
echo "    - authentik seed logout stage binding validation complete ($pass/5 assertions passed)"
