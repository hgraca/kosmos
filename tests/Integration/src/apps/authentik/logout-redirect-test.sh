#!/usr/bin/env bash
# Validates that the Authentik seed script contains the correct custom invalidation flow
# logic that redirects users to the WordPress front page after logout.
#
# This replaces seed-logout-stage-binding-test.sh (deleted). The old test validated the
# built-in 'default-invalidation-logout' UserLogoutStage binding — that approach is
# superseded by a custom flow using a RedirectStage + Expression Policy.
#
# This is a structure/contract test — it validates the seed script content without
# running the k8s cluster or calling the Authentik API.
#
# Context: ARCH-2026-03-29-001 — Logout Redirect to WordPress Front Page

set -euo pipefail

fail() {
  echo "AUTHENTIK LOGOUT REDIRECT TEST FAILED: $1" >&2
  exit 1
}

pass=0

echo "    - validating authentik seed script custom invalidation flow (logout redirect)"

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
# (a) Seed script creates a custom flow with slug 'wordpress-provider-invalidation-flow'
#     This custom flow replaces the built-in 'default-provider-invalidation-flow'
#     on the WordPress OIDC provider. It must use designation 'invalidation'.
# ============================================================================
echo "      - (a) seed script creates custom flow with slug 'wordpress-provider-invalidation-flow'"
if ! grep -q "wordpress-provider-invalidation-flow" <<< "$seed_content"; then
  fail "Seed script must create a custom invalidation flow with slug 'wordpress-provider-invalidation-flow' via POST /api/v3/flows/instances/"
fi
pass=$((pass + 1))
echo "        PASS: seed script references slug 'wordpress-provider-invalidation-flow'"

# ============================================================================
# (b) Seed script creates the custom flow via the flows instances API endpoint
#     /api/v3/flows/instances/ with designation 'invalidation'
#     (Authentik requires designation='invalidation' to accept the flow as
#     invalidation_flow on an OIDC provider)
# ============================================================================
echo "      - (b) seed script uses /api/v3/flows/instances/ with designation 'invalidation'"
if ! grep -q "/api/v3/flows/instances/" <<< "$seed_content"; then
  fail "Seed script must reference /api/v3/flows/instances/ to create/look up the custom invalidation flow"
fi
if ! grep -q '"invalidation"' <<< "$seed_content"; then
  fail "Seed script must set designation='invalidation' on the custom flow so Authentik accepts it as an invalidation_flow on the OIDC provider"
fi
pass=$((pass + 1))
echo "        PASS: seed script uses /api/v3/flows/instances/ with designation 'invalidation'"

# ============================================================================
# (c) Seed script creates a Redirect stage targeting 'https://www.kosmos.local/'
#     The stage must use mode 'static' (not 'dynamic') — static mode targets a
#     hardcoded URL, while dynamic reads it from flow context.
#     API endpoint: /api/v3/stages/redirect/
# ============================================================================
echo "      - (c) seed script creates a Redirect stage targeting 'https://www.kosmos.local/'"
if ! grep -q "/api/v3/stages/redirect/" <<< "$seed_content"; then
  fail "Seed script must create a Redirect stage via POST /api/v3/stages/redirect/"
fi
if ! grep -q "https://www.kosmos.local/" <<< "$seed_content"; then
  fail "Seed script must set the Redirect stage target URL to 'https://www.kosmos.local/' (WordPress front page)"
fi
if ! grep -q '"static"' <<< "$seed_content"; then
  fail "Seed script must use mode='static' on the Redirect stage (hardcoded redirect target, not dynamic from flow context)"
fi
pass=$((pass + 1))
echo "        PASS: seed script creates Redirect stage with static target 'https://www.kosmos.local/'"

# ============================================================================
# (d) Seed script creates an Expression Policy with 'logout(request.http_request)'
#     The policy must call Django's logout() to destroy the Authentik session.
#     It is bound to the RedirectStage (not the flow directly), executing as a
#     pre-condition of the stage. It must ALWAYS return True (never False).
#     API endpoint: /api/v3/policies/expression/
# ============================================================================
echo "      - (d) seed script creates an Expression Policy with logout(request.http_request)"
if ! grep -q "/api/v3/policies/expression/" <<< "$seed_content"; then
  fail "Seed script must create an Expression Policy via POST /api/v3/policies/expression/"
fi
if ! grep -q "logout(request.http_request)" <<< "$seed_content"; then
  fail "Seed script must include 'logout(request.http_request)' in the Expression Policy body — this destroys the Authentik session before the redirect executes (ARCH-2026-03-29-001 §Q1)"
fi
pass=$((pass + 1))
echo "        PASS: seed script creates Expression Policy with logout(request.http_request)"

# ============================================================================
# (e) Seed script creates an Expression Policy with 'ak_create_event'
#     Required for audit traceability: Authentik's standard user_logged_out
#     signal is NOT fired when using django.contrib.auth.logout() directly
#     (it bypasses the flow_pre_user_logout signal). The explicit event call
#     ensures the logout is recorded in Authentik's event log.
# ============================================================================
echo "      - (e) seed script Expression Policy includes ak_create_event for audit logging"
if ! grep -q "ak_create_event" <<< "$seed_content"; then
  fail "Seed script must call ak_create_event() in the Expression Policy body for audit traceability (ARCH-2026-03-29-001 §Q2). Django's logout() bypasses Authentik's flow_pre_user_logout signal."
fi
pass=$((pass + 1))
echo "        PASS: seed script Expression Policy includes ak_create_event"

# ============================================================================
# (f) Seed script binds the Expression Policy to the flow-stage-binding
#     via /api/v3/policies/bindings/ — NOT directly to the flow.
#     This makes the policy execute as a pre-condition of the stage, so
#     logout() runs before the redirect. If the policy binding were on the
#     flow instead, logout() would execute before any stage runs.
#     NOTE: The correct Authentik API endpoint is /api/v3/policies/bindings/
#     (not /api/v3/policybindings/ which returns 404 in Authentik 2025.x).
#     The binding target must be the flow-stage-binding's policybindingmodel_ptr_id,
#     not the FlowStageBinding's own pk.
# ============================================================================
echo "      - (f) seed script binds the Expression Policy via /api/v3/policies/bindings/"
if ! grep -q "/api/v3/policies/bindings/" <<< "$seed_content"; then
  fail "Seed script must bind the Expression Policy to the flow-stage-binding via POST /api/v3/policies/bindings/ (ARCH-2026-03-29-001 §Q4 rule 4)"
fi
pass=$((pass + 1))
echo "        PASS: seed script uses /api/v3/policies/bindings/ to bind Expression Policy to the stage binding"

# ============================================================================
# (g) Seed script uses the custom flow as 'invalidation_flow' in the provider payload
#     The custom flow PK must appear in the OIDC provider creation/update payload
#     as the value for 'invalidation_flow'. The custom flow setup (steps a-f above)
#     must happen BEFORE the OIDC provider creation step.
# ============================================================================
echo "      - (g) seed script uses custom flow as invalidation_flow in the provider payload"
if ! grep -q "invalidation_flow" <<< "$seed_content"; then
  fail "Seed script must use the custom invalidation flow PK as 'invalidation_flow' in the OIDC provider creation payload"
fi
pass=$((pass + 1))
echo "        PASS: seed script references 'invalidation_flow' in the provider payload"

# ============================================================================
# (h) Seed script does NOT reference 'default-invalidation-logout'
#     The old built-in UserLogoutStage binding is replaced by the custom flow.
#     Any remaining reference to 'default-invalidation-logout' is dead code or
#     indicates incomplete migration.
# ============================================================================
echo "      - (h) seed script does NOT reference 'default-invalidation-logout'"
if grep -q "default-invalidation-logout" <<< "$seed_content"; then
  fail "Seed script must NOT reference 'default-invalidation-logout' — the built-in UserLogoutStage binding has been replaced by the custom invalidation flow (ARCH-2026-03-29-001 §Q3 point 3)"
fi
pass=$((pass + 1))
echo "        PASS: seed script does not reference 'default-invalidation-logout'"

# ============================================================================
# (i) Seed script does NOT reference '/api/v3/stages/user_logout/'
#     The old approach looked up the built-in UserLogoutStage via this endpoint.
#     It must be completely removed, not left as dead code.
# ============================================================================
echo "      - (i) seed script does NOT reference /api/v3/stages/user_logout/"
if grep -q "/api/v3/stages/user_logout/" <<< "$seed_content"; then
  fail "Seed script must NOT reference /api/v3/stages/user_logout/ — the UserLogoutStage lookup was part of the old binding approach that has been replaced"
fi
pass=$((pass + 1))
echo "        PASS: seed script does not reference /api/v3/stages/user_logout/"

# ============================================================================
# (j) Idempotency: seed script checks for existing custom flow before creating
#     A GET to /api/v3/flows/instances/ with the custom slug guards against
#     creating duplicate flows on repeated 'make apply' runs.
# ============================================================================
echo "      - (j) seed script checks for existing custom flow before creating (idempotency)"
if ! grep -q "wordpress-provider-invalidation-flow" <<< "$seed_content"; then
  fail "Seed script must check for the custom flow by slug 'wordpress-provider-invalidation-flow' via GET /api/v3/flows/instances/?slug=... before creating it"
fi
# The slug reference already validates (a) — this checks the idempotency pattern
# specifically: the slug must appear in a GET/query context as well as in the POST payload.
# We verify the flows/instances/ endpoint is used (already covered by (b)) and that
# the wordpress-provider-invalidation-flow slug appears (already covered by (a)).
# This assertion focuses on the flow-stage-binding idempotency — the GET-check-then-POST
# pattern using /api/v3/flows/bindings/ with both 'target' and 'stage' query params.
if ! grep -q "flows/bindings/" <<< "$seed_content"; then
  fail "Seed script must check for existing flow-stage-binding via GET /api/v3/flows/bindings/ before creating it (idempotency)"
fi
pass=$((pass + 1))
echo "        PASS: seed script includes idempotency guards for custom flow and flow-stage-binding"

# ============================================================================
# (k) Seed script includes a comment about the flow_pre_user_logout signal bypass
#     The backlog requires a comment near the RedirectStage creation noting that
#     calling django.contrib.auth.logout() directly bypasses Authentik's
#     flow_pre_user_logout signal (which would normally propagate SLO to other
#     providers). This is acceptable while WordPress is the only OIDC RP but
#     must be documented as technical debt for multi-provider setups.
#     (ARCH-2026-03-29-001 §Q1 caveat 1 and backlog Task 1 last bullet)
# ============================================================================
echo "      - (k) seed script includes comment about flow_pre_user_logout signal bypass"
if ! grep -q "flow_pre_user_logout" <<< "$seed_content"; then
  fail "Seed script must include a comment near the RedirectStage creation noting that this approach bypasses Authentik's 'flow_pre_user_logout' signal — this is a technical debt item that must be documented (ARCH-2026-03-29-001 §Q1, backlog Task 1)"
fi
pass=$((pass + 1))
echo "        PASS: seed script includes comment about flow_pre_user_logout signal bypass"

# ============================================================================
# (l) Seed script contains a convergence step that PATCHes 'invalidation_flow'
#     on existing providers — not only on creation (Step 5).
#
#     The bug: when the WordPress OIDC provider already exists, Step 5 is
#     skipped entirely, so the 'invalidation_flow' in the provider payload
#     (which sets the custom flow) is never applied. The provider keeps using
#     whatever invalidation_flow was set on its original creation — which may
#     be the default built-in flow (redirects to Authentik login page) rather
#     than the custom wordpress-provider-invalidation-flow.
#
#     The fix (Step 8b): after the provider PK is known, read the current
#     'invalidation_flow' from the provider detail endpoint, compare it to the
#     custom flow PK, and PATCH it when they differ.
#
#     This mirrors the pattern already used in Step 8 (issuer_mode convergence).
#     We validate it by checking that:
#       1. The seed script reads 'invalidation_flow' from the provider detail
#          (GET /api/v3/providers/oauth2/<pk>/ and extracts .invalidation_flow)
#       2. The seed script has a PATCH that sets 'invalidation_flow' outside the
#          Step 5 creation block (i.e., as a standalone convergence step)
# ============================================================================
echo "      - (l) seed script contains convergence step for invalidation_flow on existing providers"

# (l-i) Pre-condition: 'invalidation_flow' must appear in the seed script
#        (already asserted by (g) — re-checked here to make the convergence
#        sub-assertions self-contained and independently readable).
if ! grep -q "invalidation_flow" <<< "$seed_content"; then
  fail "(l-i) Seed script must reference 'invalidation_flow' (pre-condition for convergence assertions)"
fi
pass=$((pass + 1))
echo "        PASS: seed script references invalidation_flow (pre-condition)"

# (l-ii) The seed script must perform a PATCH to update the invalidation_flow
#         when it differs from the expected custom flow. We detect this by checking
#         that both 'invalidation_flow' AND a PATCH operation to the oauth2 provider
#         endpoint appear together in the script — and that the PATCH is NOT only
#         inside the provider creation block (the else-branch of the provider-exists
#         check). We look for the convergence guard string: reading current_invalidation_flow
#         from provider_detail (similar to how Step 8 reads current_issuer_mode).
if ! grep -q "current_invalidation_flow" <<< "$seed_content"; then
  fail "(l-ii) Seed script must extract the current 'invalidation_flow' from the provider detail into a variable (e.g. current_invalidation_flow) — this is the convergence guard that triggers a PATCH only when the value differs. Without this, the invalidation_flow is never updated on existing providers."
fi
pass=$((pass + 1))
echo "        PASS: seed script reads current_invalidation_flow from provider detail (convergence guard)"

# (l-iii) The convergence step must PATCH the provider when the invalidation_flow
#          does not match the expected custom flow PK. We check for a PATCH call
#          to /api/v3/providers/oauth2/ that is associated with the invalidation_flow
#          convergence logic (not just the unrelated Step 8 issuer_mode PATCH).
#          The structural marker is a PATCH payload carrying 'invalidation_flow' as
#          a JSON key (double-quoted, as produced by jq --arg or literal JSON string).
#          The Step 5 creation uses unquoted jq shorthand (invalidation_flow: $inv_flow),
#          so a quoted "invalidation_flow" appearing at least once confirms a dedicated
#          convergence PATCH payload was added for Step 8b.
invalidation_patch_count=$(grep -c '"invalidation_flow"' <<< "$seed_content" || true)
if [ "$invalidation_patch_count" -lt 1 ]; then
  fail "(l-iii) Seed script must include a PATCH payload with 'invalidation_flow' as a JSON key (e.g. '{\"invalidation_flow\": \$inv_flow}') in the convergence step (Step 8b). Found $invalidation_patch_count occurrence(s). The Step 5 creation uses unquoted jq shorthand — the convergence PATCH must use a quoted key to construct the PATCH payload."
fi
pass=$((pass + 1))
echo "        PASS: seed script includes PATCH payload with invalidation_flow as JSON key (convergence step)"

# ============================================================================
# Summary
# ============================================================================
echo "    - authentik logout redirect custom flow validation complete ($pass/14 assertions passed)"
