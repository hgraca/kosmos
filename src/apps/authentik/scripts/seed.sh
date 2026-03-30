#!/usr/bin/env bash
# Authentik OIDC Provider and Application seed script.
#
# Creates an OAuth2/OIDC Provider and Application for WordPress SSO.
# This script is idempotent: existing Providers/Applications are skipped,
# not updated. Credential rotation requires manual deletion of the existing
# Provider/Application in Authentik before re-running.
#
# Called from the host machine via: make apply → .apply-app-seed → .run-app-script

set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
AUTHENTIK_BASE_URL="https://authentik.kosmos.local"

fail() {
  echo "AUTHENTIK OIDC SEED FAILED: $1" >&2
  exit 1
}

# ============================================================================
# Dependency checks
# ============================================================================
if ! command -v jq >/dev/null 2>&1; then
  fail "'jq' is required but not found. Install jq and retry."
fi

if ! command -v curl >/dev/null 2>&1; then
  fail "'curl' is required but not found. Install curl and retry."
fi

# ============================================================================
# Required environment variables
# ============================================================================
if [ -z "${WORDPRESS_OIDC_CLIENT_ID:-}" ]; then
  fail "WORDPRESS_OIDC_CLIENT_ID must be set in .env"
fi

if [ -z "${WORDPRESS_OIDC_CLIENT_SECRET:-}" ]; then
  fail "WORDPRESS_OIDC_CLIENT_SECRET must be set in .env"
fi

if [ -z "${AUTHENTIK_BOOTSTRAP_TOKEN:-}" ]; then
  fail "AUTHENTIK_BOOTSTRAP_TOKEN must be set in .env"
fi

if [ -z "${AUTHENTIK_BOOTSTRAP_EMAIL:-}" ]; then
  fail "AUTHENTIK_BOOTSTRAP_EMAIL must be set in .env"
fi

if [ -z "${AUTHENTIK_USER1_EMAIL:-}" ]; then
  fail "AUTHENTIK_USER1_EMAIL must be set in .env"
fi

if [ -z "${AUTHENTIK_USER1_PASSWORD:-}" ]; then
  fail "AUTHENTIK_USER1_PASSWORD must be set in .env"
fi

if [ -z "${AUTHENTIK_USER1_USERNAME:-}" ]; then
  fail "AUTHENTIK_USER1_USERNAME must be set in .env"
fi

if [ -z "${AUTHENTIK_USER2_EMAIL:-}" ]; then
  fail "AUTHENTIK_USER2_EMAIL must be set in .env"
fi

if [ -z "${AUTHENTIK_USER2_PASSWORD:-}" ]; then
  fail "AUTHENTIK_USER2_PASSWORD must be set in .env"
fi

if [ -z "${AUTHENTIK_USER2_USERNAME:-}" ]; then
  fail "AUTHENTIK_USER2_USERNAME must be set in .env"
fi

# ============================================================================
# Wait for Authentik server and worker rollout
# ============================================================================
echo "  [authentik/seed] Waiting for deployment/authentik rollout..."
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status deployment/authentik --timeout=300s >/dev/null

echo "  [authentik/seed] Waiting for deployment/authentik-worker rollout..."
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status deployment/authentik-worker --timeout=300s >/dev/null

# ============================================================================
# Verify DNS resolution for authentik.kosmos.local
# ============================================================================
echo "  [authentik/seed] Verifying DNS resolution for authentik.kosmos.local..."
dns_retries=30
dns_resolved=0
for i in $(seq 1 $dns_retries); do
  if getent hosts authentik.kosmos.local >/dev/null 2>&1; then
    dns_resolved=1
    break
  fi
  echo "  [authentik/seed] DNS not resolved yet (attempt $i/$dns_retries), waiting 5s..."
  sleep 5
done

if [ "$dns_resolved" -eq 0 ]; then
  fail "Could not resolve authentik.kosmos.local after $dns_retries attempts. Ensure /etc/hosts or DNS is configured."
fi

echo "  [authentik/seed] DNS resolved for authentik.kosmos.local"

# ============================================================================
# Poll Authentik health endpoint until ready (up to ~10 minutes)
# NOTE: TLS validation is NOT suppressed (no insecure flag) — relies on mkcert CA
# being installed in the host system trust store. If this fails with a TLS error,
# ensure you have run 'mkcert -install' on the host and regenerated certificates.
# ============================================================================
echo "  [authentik/seed] Polling Authentik health endpoint..."
health_retries=60
health_ok=0
for i in $(seq 1 $health_retries); do
  http_status=$(curl --silent --output /dev/null --write-out "%{http_code}" \
    "${AUTHENTIK_BASE_URL}/-/health/ready/" 2>/tmp/authentik_seed_curl_err || true)
  if [ "$http_status" = "200" ]; then
    health_ok=1
    break
  fi
  # On the first attempt, if curl returned no HTTP response, check for TLS errors
  # so the developer gets an actionable message instead of a 10-minute timeout.
  if [ "$i" -eq 1 ] && [ "$http_status" = "000" ]; then
    curl_err=$(cat /tmp/authentik_seed_curl_err 2>/dev/null || true)
    if echo "$curl_err" | grep -qi "ssl\|certificate\|tls"; then
      fail "TLS certificate error reaching ${AUTHENTIK_BASE_URL}. Ensure 'mkcert -install' has been run and certificates are up to date. Curl error: $curl_err"
    fi
  fi
  echo "  [authentik/seed] Health check returned $http_status (attempt $i/$health_retries), waiting 5s..."
  if [ "$i" -lt "$health_retries" ]; then
    sleep 5
  fi
done

if [ "$health_ok" -eq 0 ]; then
  fail "Authentik health endpoint did not return 200 after $health_retries attempts ($((health_retries * 5)) seconds)."
fi

echo "  [authentik/seed] Authentik is ready"

# ============================================================================
# Helper: authenticated API call with transient error retry
# Usage: authentik_api <METHOD> <path> [json-data]
# Path must start with /api/v3/ e.g. /api/v3/providers/oauth2/
# Supports GET, POST, and PATCH methods.
# Retries up to 3 times on server errors (5xx) or connection failures.
# Client errors (4xx) fail immediately without retry.
# ============================================================================
authentik_api() {
  local method="$1"
  local path="$2"
  local data="${3:-}"
  local max_retries=3
  local retry_delay=3

  local curl_args=(
    --silent
    --header "Authorization: Bearer ${AUTHENTIK_BOOTSTRAP_TOKEN}"
    --header "Content-Type: application/json"
    --header "Accept: application/json"
  )

  if [ "$method" = "POST" ] || [ "$method" = "PATCH" ]; then
    if [ -n "$data" ]; then
      curl_args+=(--data "$data")
    fi
  fi

  local attempt
  local http_code
  local response_body
  local tmpfile
  tmpfile=$(mktemp)

  for attempt in $(seq 1 $max_retries); do
    http_code=$(curl "${curl_args[@]}" --request "$method" \
      --output "$tmpfile" --write-out "%{http_code}" \
      "${AUTHENTIK_BASE_URL}${path}" 2>/dev/null || echo "000")

    response_body=$(cat "$tmpfile" 2>/dev/null || true)

    # Success (2xx) — return the body
    if [[ "$http_code" =~ ^2 ]]; then
      rm -f "$tmpfile"
      printf '%s' "$response_body"
      return 0
    fi

    # Client error (4xx) — do not retry, fail immediately
    if [[ "$http_code" =~ ^4 ]]; then
      rm -f "$tmpfile"
      printf '%s' "$response_body" >&2
      return 1
    fi

    # Server error (5xx) or connection failure (000) — retry
    if [ "$attempt" -lt "$max_retries" ]; then
      echo "  [authentik/seed] API $method $path returned HTTP $http_code (attempt $attempt/$max_retries), retrying in ${retry_delay}s..." >&2
      sleep "$retry_delay"
    fi
  done

  # All retries exhausted
  rm -f "$tmpfile"
  echo "  [authentik/seed] API $method $path failed after $max_retries attempts (last HTTP $http_code)" >&2
  printf '%s' "$response_body"
  return 1
}

# ============================================================================
# Step 1: Get authorization flow UUID
#
# After a fresh Authentik bootstrap, default flows may not be immediately
# available. Retry to accommodate initialization latency
# (~95 seconds (19 sleeps × 5 seconds between 20 attempts)).
# ============================================================================
echo "  [authentik/seed] Step 1: Looking up default-provider-authorization-implicit-consent..."

flow_lookup_attempts=20
auth_flow_pk=""
for i in $(seq 1 $flow_lookup_attempts); do
  auth_flow_response=$(authentik_api GET "/api/v3/flows/instances/?slug=default-provider-authorization-implicit-consent" || true)
  auth_flow_pk=$(echo "$auth_flow_response" | jq -r '.results[0].pk // empty')

  if [ -n "$auth_flow_pk" ]; then
    break
  fi

  if [ "$i" -lt "$flow_lookup_attempts" ]; then
    echo "  [authentik/seed] Authorization flow not found yet (attempt $i/$flow_lookup_attempts), waiting 5s..."
    sleep 5
  fi
done

if [ -z "$auth_flow_pk" ]; then
  fail "Could not find authorization flow with slug 'default-provider-authorization-implicit-consent' after $flow_lookup_attempts attempts. Response: $auth_flow_response"
fi

echo "  [authentik/seed] Authorization flow PK: $auth_flow_pk"

# ============================================================================
# Step 2: Create custom WordPress invalidation flow
#
# This custom flow replaces the built-in 'default-provider-invalidation-flow'.
# The built-in flow lands users on the Authentik login page after logout;
# this custom flow redirects them directly to the WordPress front page.
#
# NOTE on flow_pre_user_logout signal bypass:
#   The Expression Policy calls django.contrib.auth.logout() directly, which
#   skips Authentik's flow_pre_user_logout signal. That signal normally
#   propagates SLO (Single Logout) to other SAML/OIDC providers. This is
#   acceptable while WordPress is the only OIDC relying party — revisit and
#   switch to a proper UserLogoutStage-based SLO approach when adding a second
#   product service with OIDC SSO (ARCH-2026-03-29-001 §Q1).
#
# The custom flow must use designation='invalidation' for Authentik to
# accept it as an invalidation_flow on the OIDC provider (Authentik 2025.x).
# ============================================================================
echo "  [authentik/seed] Step 2: Ensuring custom invalidation flow 'wordpress-provider-invalidation-flow' exists..."
custom_flow_response=$(authentik_api GET "/api/v3/flows/instances/?slug=wordpress-provider-invalidation-flow")
custom_flow_pk=$(echo "$custom_flow_response" | jq -r '.results[0].pk // empty')

if [ -n "$custom_flow_pk" ]; then
  echo "  [authentik/seed] Custom invalidation flow already exists (PK: $custom_flow_pk), skipping creation"
else
  echo "  [authentik/seed] Step 2: Creating custom invalidation flow 'wordpress-provider-invalidation-flow'..."
  custom_flow_payload=$(jq -n '{
    name: "WordPress Provider Invalidation Flow",
    slug: "wordpress-provider-invalidation-flow",
    title: "WordPress Logout",
    designation: "invalidation",
    policy_engine_mode: "any",
    authentication: "none",
    denied_action: "message_continue",
    layout: "stacked"
  }')

  create_flow_response=$(authentik_api POST "/api/v3/flows/instances/" "$custom_flow_payload")
  custom_flow_pk=$(echo "$create_flow_response" | jq -r '.pk // empty')

  if [ -z "$custom_flow_pk" ]; then
    fail "Failed to create custom invalidation flow. Response: $create_flow_response"
  fi

  echo "  [authentik/seed] Custom invalidation flow created (PK: $custom_flow_pk)"
fi

# ============================================================================
# Step 2b: Create Expression Policy 'wordpress-logout-policy'
#
# This policy is bound to the RedirectStage flow-stage-binding and executes
# as a pre-condition of the stage. It:
#   1. Creates an explicit audit event (since flow_pre_user_logout is bypassed)
#   2. Calls Django's logout() to destroy the Authentik session
#   3. Returns True (MUST always return True — returning False skips the stage
#      and leaves the user logged in, which is the wrong outcome)
#
# The 'from django.contrib.auth import logout' import is safe — Expression
# Policies have access to Django's full Python environment (ARCH-2026-03-29-001 §Q2).
# ============================================================================
echo "  [authentik/seed] Step 2b: Ensuring Expression Policy 'wordpress-logout-policy' exists..."
logout_policy_response=$(authentik_api GET "/api/v3/policies/expression/?name=wordpress-logout-policy")
logout_policy_pk=$(echo "$logout_policy_response" | jq -r '.results[0].pk // empty')

if [ -n "$logout_policy_pk" ]; then
  echo "  [authentik/seed] Expression Policy 'wordpress-logout-policy' already exists (PK: $logout_policy_pk), skipping creation"
else
  echo "  [authentik/seed] Step 2b: Creating Expression Policy 'wordpress-logout-policy'..."
  # Use a variable for the expression body to keep jq invocation readable.
  # The policy MUST always return True — conditional logic returning False
  # would leave the user logged in to Authentik after the redirect.
  logout_policy_expression='from django.contrib.auth import logout
ak_create_event("custom_logout", user=request.user, source="wordpress-invalidation-flow")
logout(request.http_request)
return True'

  logout_policy_payload=$(jq -n \
    --arg name "wordpress-logout-policy" \
    --arg expression "$logout_policy_expression" \
    '{
      name: $name,
      expression: $expression
    }')

  create_policy_response=$(authentik_api POST "/api/v3/policies/expression/" "$logout_policy_payload")
  logout_policy_pk=$(echo "$create_policy_response" | jq -r '.pk // empty')

  if [ -z "$logout_policy_pk" ]; then
    fail "Failed to create Expression Policy 'wordpress-logout-policy'. Response: $create_policy_response"
  fi

  echo "  [authentik/seed] Expression Policy 'wordpress-logout-policy' created (PK: $logout_policy_pk)"
fi

# ============================================================================
# Step 2c: Create Redirect stage 'wordpress-logout-redirect'
#
# Uses mode='static' with a hardcoded target URL. The target is the WordPress
# front page (https://www.kosmos.local/) — this must match the WordPress ingress
# hostname. If the domain changes, re-run 'make apply' to update.
#
# NOTE on hardcoded URL:
#   The redirect target is hardcoded here rather than parameterised via an env
#   var because the domain is already hardcoded in ingress manifests, .env.dist,
#   and multiple test files. If a second OIDC RP is added in the future, the
#   architecture will need per-provider invalidation flows with dynamic redirect
#   targets (mode='redirect_stage_target' from flow context set by policy).
#   See ARCH-2026-03-29-001 §Q5 for details.
#
# NOTE on flow_pre_user_logout signal bypass (repeated for proximity):
#   This RedirectStage approach bypasses Authentik's flow_pre_user_logout signal
#   (which would normally propagate SLO). Acceptable while WordPress is the only
#   RP. Revisit when adding multi-provider SLO. (ARCH-2026-03-29-001 §Q1)
# ============================================================================
echo "  [authentik/seed] Step 2c: Ensuring Redirect stage 'wordpress-logout-redirect' exists..."
redirect_stage_response=$(authentik_api GET "/api/v3/stages/redirect/?name=wordpress-logout-redirect")
redirect_stage_pk=$(echo "$redirect_stage_response" | jq -r '.results[0].pk // empty')

if [ -n "$redirect_stage_pk" ]; then
  echo "  [authentik/seed] Redirect stage 'wordpress-logout-redirect' already exists (PK: $redirect_stage_pk), skipping creation"
else
  echo "  [authentik/seed] Step 2c: Creating Redirect stage 'wordpress-logout-redirect'..."
  redirect_stage_payload=$(jq -n '{
    name: "wordpress-logout-redirect",
    mode: "static",
    target_static: "https://www.kosmos.local/",
    keep_context: false
  }')

  create_redirect_stage_response=$(authentik_api POST "/api/v3/stages/redirect/" "$redirect_stage_payload")
  redirect_stage_pk=$(echo "$create_redirect_stage_response" | jq -r '.pk // empty')

  if [ -z "$redirect_stage_pk" ]; then
    fail "Failed to create Redirect stage 'wordpress-logout-redirect'. Response: $create_redirect_stage_response"
  fi

  echo "  [authentik/seed] Redirect stage 'wordpress-logout-redirect' created (PK: $redirect_stage_pk)"
fi

# ============================================================================
# Step 2d: Bind the Redirect stage to the custom flow at order 0
#          (idempotent: GET-check-then-POST using target + stage query params)
#          Capture the returned flow-stage-binding policybindingmodel_ptr_id —
#          it is required in Step 2e as the target for the policy binding.
#          NOTE: The policy binding target must be the policybindingmodel_ptr_id
#          of the flow-stage-binding, NOT the flow-stage-binding's own pk.
#          The pk is the FlowStageBinding object PK; the policybindingmodel_ptr_id
#          is its PolicyBindingModel parent PK which the policies/bindings API
#          uses for the target field.
# ============================================================================
echo "  [authentik/seed] Step 2d: Ensuring Redirect stage is bound to custom invalidation flow..."
stage_binding_response=$(authentik_api GET "/api/v3/flows/bindings/?target=${custom_flow_pk}&stage=${redirect_stage_pk}")
stage_binding_count=$(echo "$stage_binding_response" | jq '.results | length')

flow_stage_binding_pk=""
flow_stage_binding_policy_target=""
if [ "$stage_binding_count" -gt 0 ]; then
  flow_stage_binding_pk=$(echo "$stage_binding_response" | jq -r '.results[0].pk // empty')
  if [ -z "$flow_stage_binding_pk" ] || [ "$flow_stage_binding_pk" = "null" ]; then
    fail "Could not retrieve flow-stage-binding PK from existing binding. Response: $stage_binding_response"
  fi
  flow_stage_binding_policy_target=$(echo "$stage_binding_response" | jq -r '.results[0].policybindingmodel_ptr_id // empty')
  if [ -z "$flow_stage_binding_policy_target" ] || [ "$flow_stage_binding_policy_target" = "null" ]; then
    fail "Could not retrieve flow-stage-binding policybindingmodel_ptr_id from existing binding. Response: $stage_binding_response"
  fi
  echo "  [authentik/seed] Redirect stage already bound to custom flow (binding PK: $flow_stage_binding_pk), skipping"
else
  echo "  [authentik/seed] Step 2d: Binding Redirect stage to custom invalidation flow at order 0..."
  stage_binding_payload=$(jq -n \
    --arg target "$custom_flow_pk" \
    --arg stage "$redirect_stage_pk" \
    '{
      target: $target,
      stage: $stage,
      "order": 0,
      enabled: true
    }')

  create_stage_binding_response=$(authentik_api POST "/api/v3/flows/bindings/" "$stage_binding_payload")
  flow_stage_binding_pk=$(echo "$create_stage_binding_response" | jq -r '.pk // empty')

  if [ -z "$flow_stage_binding_pk" ] || [ "$flow_stage_binding_pk" = "null" ]; then
    fail "Failed to bind Redirect stage to custom flow. Response: $create_stage_binding_response"
  fi

  flow_stage_binding_policy_target=$(echo "$create_stage_binding_response" | jq -r '.policybindingmodel_ptr_id // empty')
  if [ -z "$flow_stage_binding_policy_target" ] || [ "$flow_stage_binding_policy_target" = "null" ]; then
    fail "Could not retrieve flow-stage-binding policybindingmodel_ptr_id from POST response. Response: $create_stage_binding_response"
  fi

  echo "  [authentik/seed] Redirect stage bound to custom flow (flow-stage-binding PK: $flow_stage_binding_pk)"
fi

# ============================================================================
# Step 2e: Bind the Expression Policy to the flow-stage-binding
#          IMPORTANT: The 'target' here is the flow-stage-binding's
#          policybindingmodel_ptr_id (from Step 2d), NOT the stage PK nor the
#          flow-stage-binding's own pk. The policies/bindings API requires the
#          PolicyBindingModel parent PK as the target.
#          (idempotent: GET-check-then-POST using target + policy query params)
# ============================================================================
echo "  [authentik/seed] Step 2e: Ensuring Expression Policy is bound to flow-stage-binding..."
policy_binding_response=$(authentik_api GET "/api/v3/policies/bindings/?target=${flow_stage_binding_policy_target}&policy=${logout_policy_pk}")
policy_binding_count=$(echo "$policy_binding_response" | jq '.results | length')

if [ "$policy_binding_count" -gt 0 ]; then
  echo "  [authentik/seed] Expression Policy already bound to flow-stage-binding, skipping"
else
  echo "  [authentik/seed] Step 2e: Binding Expression Policy to flow-stage-binding..."
  policy_binding_payload=$(jq -n \
    --arg target "$flow_stage_binding_policy_target" \
    --arg policy "$logout_policy_pk" \
    '{
      target: $target,
      policy: $policy,
      "order": 0,
      enabled: true,
      timeout: 30,
      negate: false
    }')

  create_policy_binding_response=$(authentik_api POST "/api/v3/policies/bindings/" "$policy_binding_payload")
  policy_binding_pk=$(echo "$create_policy_binding_response" | jq -r '.pk // empty')

  if [ -z "$policy_binding_pk" ] || [ "$policy_binding_pk" = "null" ]; then
    fail "Failed to bind Expression Policy to flow-stage-binding. Response: $create_policy_binding_response"
  fi

  echo "  [authentik/seed] Expression Policy bound to flow-stage-binding (policy-binding PK: $policy_binding_pk)"
fi

# ============================================================================
# Step 3: Get OIDC scope property_mappings (openid, email, profile)
#         Endpoint: /api/v3/propertymappings/provider/scope/
#         Filter by scope_name to retrieve UUIDs for token claims
# ============================================================================
echo "  [authentik/seed] Step 3: Looking up OIDC scope property mappings..."
scope_response=$(authentik_api GET "/api/v3/propertymappings/provider/scope/?scope_name__in=openid,email,profile")
scope_count=$(echo "$scope_response" | jq '.results | length')

if [ "$scope_count" -lt 3 ]; then
  fail "Expected at least 3 scope property mappings (openid, email, profile) but found $scope_count. Response: $scope_response"
fi

scope_uuids=$(echo "$scope_response" | jq '[.results[].pk]')
echo "  [authentik/seed] Scope property mappings found: $scope_count (UUIDs: $scope_uuids)"

# ============================================================================
# Step 3b: Create or find the custom 'groups' OIDC scope property mapping
#
# Authentik does NOT ship a built-in 'groups' scope property mapping.
# This step creates a custom one that includes the groups claim in OIDC tokens.
# The expression returns a dict with a 'groups' key containing all group names
# the user belongs to — this becomes the 'groups' claim in the token.
#
# Idempotency: GET /api/v3/propertymappings/provider/scope/?scope_name=groups
#   - If exists: capture PK, skip creation
#   - If not: create via POST
#
# Convergence: after create-or-find, read the current expression and PATCH
# if it differs from the desired value (same pattern as Step 8 / Step 8b).
# ============================================================================
echo "  [authentik/seed] Step 3b: Ensuring custom 'groups' OIDC scope property mapping exists..."

desired_groups_expression='return {"groups": [group.name for group in user.ak_groups.all()]}'

groups_scope_response=$(authentik_api GET "/api/v3/propertymappings/provider/scope/?scope_name=groups")
groups_scope_count=$(echo "$groups_scope_response" | jq '.results | length')

groups_scope_pk=""
if [ "$groups_scope_count" -gt 0 ]; then
  groups_scope_pk=$(echo "$groups_scope_response" | jq -r '.results[0].pk // empty')
  if [ -z "$groups_scope_pk" ] || [ "$groups_scope_pk" = "null" ]; then
    fail "Could not retrieve 'groups' scope PK from existing mapping. Response: $groups_scope_response"
  fi
  echo "  [authentik/seed] Custom 'groups' scope property mapping already exists (PK: $groups_scope_pk), skipping creation"
else
  echo "  [authentik/seed] Step 3b: Creating custom 'groups' scope property mapping..."
  groups_scope_payload=$(jq -n \
    --arg expression "$desired_groups_expression" \
    '{
      name: "Groups OIDC Scope",
      scope_name: "groups",
      expression: $expression
    }')

  create_groups_scope_response=$(authentik_api POST "/api/v3/propertymappings/provider/scope/" "$groups_scope_payload")
  groups_scope_pk=$(echo "$create_groups_scope_response" | jq -r '.pk // empty')

  if [ -z "$groups_scope_pk" ] || [ "$groups_scope_pk" = "null" ]; then
    fail "Failed to create custom 'groups' scope property mapping. Response: $create_groups_scope_response"
  fi

  echo "  [authentik/seed] Custom 'groups' scope property mapping created (PK: $groups_scope_pk)"
fi

# Convergence: ensure the expression is correct on every run (PATCH if it differs)
groups_scope_detail=$(authentik_api GET "/api/v3/propertymappings/provider/scope/${groups_scope_pk}/")
current_expression=$(echo "$groups_scope_detail" | jq -r '.expression // empty')

if [ "$current_expression" = "$desired_groups_expression" ]; then
  echo "  [authentik/seed] Groups scope expression is already correct, skipping PATCH"
else
  echo "  [authentik/seed] Updating groups scope expression (current differs from desired)..."
  patch_payload=$(jq -n --arg expression "$desired_groups_expression" '{"expression": $expression}')
  patch_response=$(authentik_api PATCH "/api/v3/propertymappings/provider/scope/${groups_scope_pk}/" "$patch_payload")
  updated_expression=$(echo "$patch_response" | jq -r '.expression // empty')

  if [ "$updated_expression" != "$desired_groups_expression" ]; then
    fail "Failed to update groups scope expression. Response: $patch_response"
  fi

  echo "  [authentik/seed] Groups scope expression updated"
fi

# Append the groups scope PK to scope_uuids so it is included in provider property_mappings
scope_uuids=$(echo "$scope_uuids" | jq --arg gpk "$groups_scope_pk" '. + [$gpk]')
echo "  [authentik/seed] Groups scope PK appended to scope_uuids (now: $scope_uuids)"

# ============================================================================
# Step 3c: Look up the Authentik self-signed certificate keypair
#
# Authentik auto-generates a self-signed certificate ("authentik Self-signed
# Certificate") at first startup. This keypair is used as the signing_key on
# the OIDC provider — without it, the JWKS endpoint (/application/o/wordpress/jwks/)
# returns {} (empty JSON, no 'keys' array) and WordPress SSO fails with
# 'jwks-invalid-format'.
# ============================================================================
echo "  [authentik/seed] Step 3c: Looking up Authentik self-signed certificate keypair..."
cert_response=$(authentik_api GET "/api/v3/crypto/certificatekeypairs/?name=authentik+Self-signed+Certificate&has_key=true")
cert_pk=$(echo "$cert_response" | jq -r '.results[0].pk // empty')

if [ -z "$cert_pk" ]; then
  fail "Could not find certificate keypair 'authentik Self-signed Certificate' with a private key. The OIDC provider needs a signing_key for JWKS. Response: $cert_response"
fi

echo "  [authentik/seed] Certificate keypair PK: $cert_pk"

# ============================================================================
# Step 4: Check if OAuth2 Provider named 'wordpress' already exists
#         Use exact match: ?name=wordpress (NOT ?search= to avoid false positives)
# ============================================================================
echo "  [authentik/seed] Step 4: Checking for existing OAuth2 Provider 'wordpress'..."
provider_response=$(authentik_api GET "/api/v3/providers/oauth2/?name=wordpress")
provider_count=$(echo "$provider_response" | jq '.results | length')

provider_pk=""
if [ "$provider_count" -gt 0 ]; then
  provider_pk=$(echo "$provider_response" | jq -r '.results[0].pk')
  echo "  [authentik/seed] OAuth2 Provider 'wordpress' already exists (PK: $provider_pk), skipping creation"
else
  # ============================================================================
  # Step 5: Create the OAuth2 Provider
  # ============================================================================
  echo "  [authentik/seed] Step 5: Creating OAuth2 Provider 'wordpress'..."

  # redirect_uris must be an array of {matching_mode, url} objects (Authentik 2025.x API).
  # Both redirect URIs are required: kosmos.local for direct access and
  # www.kosmos.local because WordPress siteurl is www.kosmos.local and the
  # openid-connect-generic plugin derives redirect_uri from admin_url().
  # The action name uses hyphens (openid-connect-authorize) as registered
  # by the openid-connect-generic plugin's AJAX handler — NOT underscores.
  # invalidation_flow uses the custom flow PK (wordpress-provider-invalidation-flow)
  # created in Step 2, NOT the built-in default-provider-invalidation-flow.
  # The custom flow redirects users to https://www.kosmos.local/ after logout.
  provider_payload=$(jq -n \
    --arg name "wordpress" \
    --arg auth_flow "$auth_flow_pk" \
    --arg inv_flow "$custom_flow_pk" \
    --arg client_type "confidential" \
    --arg client_id "$WORDPRESS_OIDC_CLIENT_ID" \
    --arg client_secret "$WORDPRESS_OIDC_CLIENT_SECRET" \
    --arg signing_key "$cert_pk" \
    --argjson property_mappings "$scope_uuids" \
    '{
      name: $name,
      authorization_flow: $auth_flow,
      invalidation_flow: $inv_flow,
      client_type: $client_type,
      client_id: $client_id,
      client_secret: $client_secret,
      signing_key: $signing_key,
      redirect_uris: [
        {matching_mode: "strict", url: "https://kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize"},
        {matching_mode: "strict", url: "https://www.kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize"}
      ],
      property_mappings: $property_mappings
    }')

  create_provider_response=$(authentik_api POST "/api/v3/providers/oauth2/" "$provider_payload")
  provider_pk=$(echo "$create_provider_response" | jq -r '.pk // empty')

  if [ -z "$provider_pk" ]; then
    fail "Failed to create OAuth2 Provider. Response: $create_provider_response"
  fi

  echo "  [authentik/seed] OAuth2 Provider 'wordpress' created (PK: $provider_pk)"
fi

# ============================================================================
# Step 6: Check if Application with slug 'wordpress' already exists
#         Use exact match: ?slug=wordpress (NOT ?search= to avoid false positives)
# ============================================================================
echo "  [authentik/seed] Step 6: Checking for existing Application with slug 'wordpress'..."
app_response=$(authentik_api GET "/api/v3/core/applications/?slug=wordpress")
app_count=$(echo "$app_response" | jq '.results | length')

if [ "$app_count" -gt 0 ]; then
  app_name=$(echo "$app_response" | jq -r '.results[0].name')
  echo "  [authentik/seed] Application 'wordpress' (name: $app_name) already exists, skipping creation"
else
  # ============================================================================
  # Step 7: Create the Application
  # ============================================================================
  echo "  [authentik/seed] Step 7: Creating Application 'WordPress'..."

  app_payload=$(jq -n \
    --arg name "WordPress" \
    --arg slug "wordpress" \
    --argjson provider "$provider_pk" \
    '{
      name: $name,
      slug: $slug,
      provider: $provider
    }')

  create_app_response=$(authentik_api POST "/api/v3/core/applications/" "$app_payload")
  app_slug=$(echo "$create_app_response" | jq -r '.slug // empty')

  if [ -z "$app_slug" ]; then
    fail "Failed to create Application. Response: $create_app_response"
  fi

  echo "  [authentik/seed] Application 'WordPress' created (slug: $app_slug)"
fi

# ============================================================================
# Step 8: Ensure the WordPress provider uses issuer_mode=global
#         This guarantees tokens always carry iss=https://authentik.kosmos.local/...
#         regardless of whether the token endpoint was called via the internal
#         (http://authentik/...) or external (https://authentik.kosmos.local/...)
#         URL. Without this, tokens issued via the internal endpoint carry
#         iss=http://authentik/..., which breaks both WordPress OIDC validation
#         and Authentik's own id_token_hint validation during RP-initiated logout.
# ============================================================================
echo "  [authentik/seed] Step 8: Ensuring WordPress provider uses issuer_mode=global..."
provider_detail=$(authentik_api GET "/api/v3/providers/oauth2/${provider_pk}/")
current_issuer_mode=$(echo "$provider_detail" | jq -r '.issuer_mode // empty')

if [ "$current_issuer_mode" = "global" ]; then
  echo "  [authentik/seed] Provider issuer_mode is already 'global', skipping"
else
  echo "  [authentik/seed] Updating provider issuer_mode from '$current_issuer_mode' to 'global'..."
  patch_payload=$(jq -n '{"issuer_mode": "global"}')
  patch_response=$(authentik_api PATCH "/api/v3/providers/oauth2/${provider_pk}/" "$patch_payload")
  updated_issuer_mode=$(echo "$patch_response" | jq -r '.issuer_mode // empty')

  if [ "$updated_issuer_mode" != "global" ]; then
    fail "Failed to set issuer_mode=global on provider $provider_pk. Response: $patch_response"
  fi

  echo "  [authentik/seed] Provider issuer_mode updated to 'global'"
fi

# ============================================================================
# Step 8b: Ensure the WordPress provider uses the custom invalidation flow
#
# The bug this fixes: when the WordPress OIDC provider already exists (Step 4),
# Step 5 (provider creation) is skipped entirely. The invalidation_flow set in
# the Step 5 creation payload is therefore never applied to pre-existing providers.
# A provider originally created before the custom wordpress-provider-invalidation-flow
# existed will keep using whatever invalidation_flow was set at creation time —
# which is typically the built-in default-provider-invalidation-flow that shows
# a confirmation page and then redirects users to the Authentik login page instead
# of back to the WordPress front page.
#
# The fix mirrors the issuer_mode convergence pattern used in Step 8: read the
# current value from the provider detail, compare it to the desired value, and
# PATCH only when they differ. This is idempotent and safe to run on every
# 'make apply' regardless of whether the provider was just created or already existed.
# ============================================================================
echo "  [authentik/seed] Step 8b: Ensuring WordPress provider uses custom invalidation flow..."
current_invalidation_flow=$(echo "$provider_detail" | jq -r '.invalidation_flow // empty')

if [ "$current_invalidation_flow" = "$custom_flow_pk" ]; then
  echo "  [authentik/seed] Provider invalidation_flow is already set to custom flow, skipping"
else
  echo "  [authentik/seed] Updating provider invalidation_flow from '$current_invalidation_flow' to custom flow '$custom_flow_pk'..."
  patch_payload=$(jq -n --arg inv_flow "$custom_flow_pk" '{"invalidation_flow": $inv_flow}')
  patch_response=$(authentik_api PATCH "/api/v3/providers/oauth2/${provider_pk}/" "$patch_payload")
  updated_invalidation_flow=$(echo "$patch_response" | jq -r '.invalidation_flow // empty')

  if [ "$updated_invalidation_flow" != "$custom_flow_pk" ]; then
    fail "Failed to set invalidation_flow on provider $provider_pk. Response: $patch_response"
  fi

  echo "  [authentik/seed] Provider invalidation_flow updated to custom flow"
fi

# ============================================================================
# Step 8c: Ensure the WordPress provider's property_mappings includes the groups scope
#
# Providers created before Step 3b (groups scope creation) was added will not
# have the groups scope PK in their property_mappings — the Step 5 creation
# payload only included it from this run onward. This convergence step ensures
# the groups scope PK is always present in the provider's property_mappings,
# following the same read-compare-PATCH pattern as Step 8 (issuer_mode) and
# Step 8b (invalidation_flow).
# ============================================================================
echo "  [authentik/seed] Step 8c: Ensuring WordPress provider property_mappings includes groups scope..."
provider_detail_8c=$(authentik_api GET "/api/v3/providers/oauth2/${provider_pk}/")
current_property_mappings=$(echo "$provider_detail_8c" | jq '.property_mappings')
groups_scope_in_mappings=$(echo "$current_property_mappings" | jq --arg gpk "$groups_scope_pk" 'map(. == $gpk) | any')

if [ "$groups_scope_in_mappings" = "true" ]; then
  echo "  [authentik/seed] Provider property_mappings already includes groups scope, skipping"
else
  echo "  [authentik/seed] Adding groups scope PK to provider property_mappings..."
  updated_property_mappings=$(echo "$current_property_mappings" | jq --arg gpk "$groups_scope_pk" '. + [$gpk]')
  patch_payload=$(jq -n --argjson mappings "$updated_property_mappings" '{"property_mappings": $mappings}')
  patch_response=$(authentik_api PATCH "/api/v3/providers/oauth2/${provider_pk}/" "$patch_payload")
  verify_groups_in_mappings=$(echo "$patch_response" | jq --arg gpk "$groups_scope_pk" '.property_mappings | map(. == $gpk) | any')

  if [ "$verify_groups_in_mappings" != "true" ]; then
    fail "Failed to add groups scope to provider property_mappings. Response: $patch_response"
  fi

  echo "  [authentik/seed] Provider property_mappings updated to include groups scope"
fi

# ============================================================================
# Step 8d: Ensure the WordPress provider's signing_key is set
#
# Providers created before Step 3c (certificate keypair lookup) was added will
# have signing_key=null, causing the JWKS endpoint to return {} (no keys array).
# This convergence step ensures signing_key is always set to the Authentik
# self-signed certificate keypair, following the same read-compare-PATCH pattern
# as Step 8 (issuer_mode), Step 8b (invalidation_flow), and Step 8c (property_mappings).
# ============================================================================
echo "  [authentik/seed] Step 8d: Ensuring WordPress provider signing_key is set..."
provider_detail_8d=$(authentik_api GET "/api/v3/providers/oauth2/${provider_pk}/")
current_signing_key=$(echo "$provider_detail_8d" | jq -r '.signing_key // empty')

if [ "$current_signing_key" = "$cert_pk" ]; then
  echo "  [authentik/seed] Provider signing_key is already set to the self-signed certificate, skipping"
else
  echo "  [authentik/seed] Updating provider signing_key from '$current_signing_key' to '$cert_pk'..."
  patch_payload=$(jq -n --arg sk "$cert_pk" '{"signing_key": $sk}')
  patch_response=$(authentik_api PATCH "/api/v3/providers/oauth2/${provider_pk}/" "$patch_payload")
  updated_signing_key=$(echo "$patch_response" | jq -r '.signing_key // empty')

  if [ "$updated_signing_key" != "$cert_pk" ]; then
    fail "Failed to set signing_key on provider $provider_pk. Response: $patch_response"
  fi

  echo "  [authentik/seed] Provider signing_key updated to self-signed certificate"
fi

# ============================================================================
# Step 9: Ensure redirect_uris includes post-logout redirect URIs
#         Authentik validates post_logout_redirect_uri against the provider's
#         redirect_uris list. The OIDC plugin uses home_url() (https://www.kosmos.local/)
#         as the post_logout_redirect_uri (login_type=auto redirects home, not to
#         wp-login.php?loggedout=true). Both kosmos.local and www.kosmos.local
#         variants are needed. This step is idempotent: it only PATCHes when the
#         required URIs are not already present.
# ============================================================================
echo "  [authentik/seed] Step 9: Ensuring redirect_uris includes post-logout redirect URIs..."
current_uris_json=$(authentik_api GET "/api/v3/providers/oauth2/${provider_pk}/" | jq '.redirect_uris')

required_uris=$(jq -n '[
  {matching_mode: "strict", url: "https://kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize"},
  {matching_mode: "strict", url: "https://www.kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize"},
  {matching_mode: "strict", url: "https://kosmos.local/"},
  {matching_mode: "strict", url: "https://www.kosmos.local/"}
]')

# Merge: add any required URI not already present
merged_uris=$(jq -n \
  --argjson current "$current_uris_json" \
  --argjson required "$required_uris" \
  '$current + ($required | map(select(. as $r | $current | map(.url) | index($r.url) | not)))')

current_urls=$(echo "$current_uris_json" | jq -r '.[].url' | sort)
required_urls=$(echo "$required_uris" | jq -r '.[].url' | sort)

if [ "$current_urls" = "$(echo "$merged_uris" | jq -r '.[].url' | sort)" ] && \
   echo "$current_urls" | grep -q "https://www.kosmos.local/$" && \
   echo "$current_urls" | grep -q "https://kosmos.local/$"; then
  echo "  [authentik/seed] redirect_uris already includes post-logout URIs, skipping"
else
  echo "  [authentik/seed] Patching redirect_uris to include post-logout redirect URIs..."
  patch_payload=$(jq -n --argjson uris "$merged_uris" '{"redirect_uris": $uris}')
  patch_response=$(authentik_api PATCH "/api/v3/providers/oauth2/${provider_pk}/" "$patch_payload")
  updated_count=$(echo "$patch_response" | jq '.redirect_uris | length')
  if [ "$updated_count" -lt 4 ]; then
    fail "Failed to update redirect_uris on provider $provider_pk. Response: $patch_response"
  fi
  echo "  [authentik/seed] redirect_uris updated (${updated_count} URIs registered)"
fi

# ============================================================================
# Step 10: Create 'kosmos-admins' group and assign the bootstrap admin user
#
# The 'kosmos-admins' group is the single source of truth for platform-wide
# admin access across all Kosmos applications. Members of this group receive
# full admin access in every application that maps OIDC group claims to roles.
#
# NOTE on is_superuser: true — this is INTENTIONAL for the kosmos-admins group.
# Setting is_superuser: true grants full Authentik admin access to all group
# members (not just WordPress admin). Any user added to kosmos-admins via the
# Authentik UI receives full Authentik superuser privileges. Do not remove this
# flag — it is required for platform administrators to manage the Authentik
# identity provider itself. (ARCH-2026-03-29-001 Task 1)
# ============================================================================
echo "  [authentik/seed] Step 10: Ensuring 'kosmos-admins' group exists..."

# Use exact name filter ?name=kosmos-admins (NOT ?search= — broad text search risks
# false positives on groups like 'kosmos-admins-extra')
group_response=$(authentik_api GET "/api/v3/core/groups/?name=kosmos-admins")
group_count=$(echo "$group_response" | jq '.results | length')

admin_group_pk=""
if [ "$group_count" -gt 0 ]; then
  admin_group_pk=$(echo "$group_response" | jq -r '.results[0].pk // empty')
  if [ -z "$admin_group_pk" ] || [ "$admin_group_pk" = "null" ]; then
    fail "Could not retrieve 'kosmos-admins' group PK from existing group. Response: $group_response"
  fi
  echo "  [authentik/seed] Group 'kosmos-admins' already exists (PK: $admin_group_pk), skipping creation"
else
  echo "  [authentik/seed] Step 10: Creating 'kosmos-admins' group..."
  group_payload=$(jq -n '{
    name: "kosmos-admins",
    is_superuser: true
  }')

  create_group_response=$(authentik_api POST "/api/v3/core/groups/" "$group_payload")
  admin_group_pk=$(echo "$create_group_response" | jq -r '.pk // empty')

  if [ -z "$admin_group_pk" ] || [ "$admin_group_pk" = "null" ]; then
    fail "Failed to create 'kosmos-admins' group. Response: $create_group_response"
  fi

  echo "  [authentik/seed] Group 'kosmos-admins' created (PK: $admin_group_pk)"
fi

# ============================================================================
# Step 10a: Convergence PATCH for is_superuser on the kosmos-admins group
#
# Ensures is_superuser is always true, even if manually changed in the UI.
# Follows the same convergence pattern as Step 8 (issuer_mode) and Step 8b
# (invalidation_flow): read current value → compare → PATCH only if different.
# ============================================================================
echo "  [authentik/seed] Step 10a: Ensuring 'kosmos-admins' group has is_superuser=true..."
group_detail=$(authentik_api GET "/api/v3/core/groups/${admin_group_pk}/")
current_is_superuser=$(echo "$group_detail" | jq -r '.is_superuser')

if [ "$current_is_superuser" = "true" ]; then
  echo "  [authentik/seed] Group 'kosmos-admins' is_superuser is already true, skipping"
else
  echo "  [authentik/seed] Updating 'kosmos-admins' group is_superuser from '$current_is_superuser' to true..."
  patch_payload=$(jq -n '{"is_superuser": true}')
  patch_response=$(authentik_api PATCH "/api/v3/core/groups/${admin_group_pk}/" "$patch_payload")
  updated_is_superuser=$(echo "$patch_response" | jq -r '.is_superuser')

  if [ "$updated_is_superuser" != "true" ]; then
    fail "Failed to set is_superuser=true on 'kosmos-admins' group. Response: $patch_response"
  fi

  echo "  [authentik/seed] Group 'kosmos-admins' is_superuser updated to true"
fi

# ============================================================================
# Step 10b: Look up the bootstrap admin user by email with retry loop
#
# The bootstrap admin user may not yet exist when this step runs — Authentik
# bootstraps the user asynchronously after first startup. Retry for up to
# ~195 seconds (39 sleeps × 5 seconds between 40 attempts).
# ============================================================================
echo "  [authentik/seed] Step 10b: Looking up bootstrap admin user (${AUTHENTIK_BOOTSTRAP_EMAIL})..."

if [ -z "${AUTHENTIK_BOOTSTRAP_EMAIL:-}" ]; then
  fail "AUTHENTIK_BOOTSTRAP_EMAIL must be set to look up the admin user for group assignment"
fi

admin_user_pk=""
user_lookup_attempts=40
for i in $(seq 1 $user_lookup_attempts); do
  user_response=$(authentik_api GET "/api/v3/core/users/?email=${AUTHENTIK_BOOTSTRAP_EMAIL}" || true)
  admin_user_pk=$(echo "$user_response" | jq -r '.results[0].pk // empty')
  if [ -n "$admin_user_pk" ] && [ "$admin_user_pk" != "null" ]; then
    break
  fi
  if [ "$i" -lt "$user_lookup_attempts" ]; then
    echo "  [authentik/seed] Admin user not found yet (attempt $i/$user_lookup_attempts), waiting 5s..."
    sleep 5
  fi
done

if [ -z "$admin_user_pk" ] || [ "$admin_user_pk" = "null" ]; then
  fail "Could not find bootstrap admin user with email '${AUTHENTIK_BOOTSTRAP_EMAIL}' after $user_lookup_attempts attempts. Response: $user_response"
fi

echo "  [authentik/seed] Bootstrap admin user found (PK: $admin_user_pk)"

# ============================================================================
# Step 10c: Add admin user to 'kosmos-admins' group (idempotent)
#
# Check current group membership before calling add_user to avoid unnecessary
# API calls on every 'make apply' run. The add_user endpoint is itself idempotent
# in Authentik 2025.x, but an explicit check produces clearer log output.
# Inspect the 'users' array in the group detail to determine membership.
# ============================================================================
echo "  [authentik/seed] Step 10c: Checking if admin user is already a member of 'kosmos-admins'..."
group_detail_fresh=$(authentik_api GET "/api/v3/core/groups/${admin_group_pk}/")
is_already_member=$(echo "$group_detail_fresh" | jq --argjson user_pk "$admin_user_pk" '.users | map(. == $user_pk) | any')

if [ "$is_already_member" = "true" ]; then
  echo "  [authentik/seed] Admin user (PK: $admin_user_pk) is already a member of 'kosmos-admins', skipping add_user"
else
  echo "  [authentik/seed] Adding admin user (PK: $admin_user_pk) to 'kosmos-admins' group..."
  add_user_payload=$(jq -n --argjson pk "$admin_user_pk" '{"pk": $pk}')
  add_user_response=$(authentik_api POST "/api/v3/core/groups/${admin_group_pk}/add_user/" "$add_user_payload")
  if [ -n "$add_user_response" ]; then
    # 204 No Content returns empty body; non-empty body may indicate an error
    echo "  [authentik/seed] add_user response (may indicate error): $add_user_response"
  fi
  echo "  [authentik/seed] Admin user added to 'kosmos-admins' group"
fi

# ============================================================================
# Step 11: Ensure 'kosmos-users' group exists
#
# The 'kosmos-users' group represents regular (non-admin) platform users who
# must NOT have access to any admin backoffice. This group has is_superuser: false
# intentionally — it is the direct counterpart to 'kosmos-admins' (is_superuser: true).
#
# Any user added to kosmos-users via the Authentik UI receives regular-user
# privileges only, not Authentik admin access. This is by design.
# (ARCH-2026-03-29-001 Task 1 — Platform User Role)
# ============================================================================
echo "  [authentik/seed] Step 11: Ensuring 'kosmos-users' group exists..."

# Use exact name filter ?name=kosmos-users (NOT ?search= — broad text search risks
# false positives on groups like 'kosmos-users-extra')
users_group_response=$(authentik_api GET "/api/v3/core/groups/?name=kosmos-users")
users_group_count=$(echo "$users_group_response" | jq '.results | length')

users_group_pk=""
if [ "$users_group_count" -gt 0 ]; then
  users_group_pk=$(echo "$users_group_response" | jq -r '.results[0].pk // empty')
  if [ -z "$users_group_pk" ] || [ "$users_group_pk" = "null" ]; then
    fail "Could not retrieve 'kosmos-users' group PK from existing group. Response: $users_group_response"
  fi
  echo "  [authentik/seed] Group 'kosmos-users' already exists (PK: $users_group_pk), skipping creation"
else
  echo "  [authentik/seed] Step 11: Creating 'kosmos-users' group..."
  users_group_payload=$(jq -n '{
    name: "kosmos-users",
    is_superuser: false
  }')

  create_users_group_response=$(authentik_api POST "/api/v3/core/groups/" "$users_group_payload")
  users_group_pk=$(echo "$create_users_group_response" | jq -r '.pk // empty')

  if [ -z "$users_group_pk" ] || [ "$users_group_pk" = "null" ]; then
    fail "Failed to create 'kosmos-users' group. Response: $create_users_group_response"
  fi

  echo "  [authentik/seed] Group 'kosmos-users' created (PK: $users_group_pk)"
fi

# ============================================================================
# Step 11a: Convergence PATCH for is_superuser on the kosmos-users group
#
# Ensures is_superuser is always false, even if manually changed in the UI.
# Follows the same convergence pattern as Step 10a (is_superuser for kosmos-admins):
# read current value → compare → PATCH only if different.
#
# This prevents accidental superuser escalation of the kosmos-users group via
# the Authentik admin UI. is_superuser: false is intentional for this group.
# ============================================================================
echo "  [authentik/seed] Step 11a: Ensuring 'kosmos-users' group has is_superuser=false..."
users_group_detail=$(authentik_api GET "/api/v3/core/groups/${users_group_pk}/")
current_users_is_superuser=$(echo "$users_group_detail" | jq -r '.is_superuser')

if [ "$current_users_is_superuser" = "false" ]; then
  echo "  [authentik/seed] Group 'kosmos-users' is_superuser is already false, skipping"
else
  echo "  [authentik/seed] Updating 'kosmos-users' group is_superuser from '$current_users_is_superuser' to false..."
  users_patch_payload=$(jq -n '{"is_superuser": false}')
  users_patch_response=$(authentik_api PATCH "/api/v3/core/groups/${users_group_pk}/" "$users_patch_payload")
  updated_users_is_superuser=$(echo "$users_patch_response" | jq -r '.is_superuser')

  if [ "$updated_users_is_superuser" != "false" ]; then
    fail "Failed to set is_superuser=false on 'kosmos-users' group. Response: $users_patch_response"
  fi

  echo "  [authentik/seed] Group 'kosmos-users' is_superuser updated to false"
fi

# ============================================================================
# Step 12: Create regular platform users and assign to 'kosmos-users' group
#
# Creates two regular users (user1, user2) defined by AUTHENTIK_USER<N>_EMAIL,
# AUTHENTIK_USER<N>_PASSWORD, and AUTHENTIK_USER<N>_USERNAME env vars.
#
# Each user is:
#   - Created with is_active: true and NO superuser privileges
#   - Assigned a password on EVERY run (convergence — ensures env password is
#     always in effect, supporting password rotation via 'make apply')
#   - Added to the 'kosmos-users' group (idempotent membership check first)
#
# Guard: each user's email must not equal AUTHENTIK_BOOTSTRAP_EMAIL — this
# prevents accidentally overwriting the admin account credentials.
#
# Null-string guards are applied to all jq -r PK extractions per MEMORY
# lesson 2026-03-29 ("jq -r returns the literal string 'null', not empty,
# when a field is missing; set -euo pipefail does not catch this").
# ============================================================================
echo "  [authentik/seed] Step 12: Creating regular platform users and assigning to 'kosmos-users'..."

for user_num in 1 2; do
  email_var="AUTHENTIK_USER${user_num}_EMAIL"
  pass_var="AUTHENTIK_USER${user_num}_PASSWORD"
  user_var="AUTHENTIK_USER${user_num}_USERNAME"
  user_email="${!email_var}"
  user_password="${!pass_var}"
  user_username="${!user_var}"

  echo "  [authentik/seed] Step 12 (user${user_num}): Processing user '$user_username' ($user_email)..."

  # Guard: prevent collision with the bootstrap admin account
  if [ "$user_email" = "$AUTHENTIK_BOOTSTRAP_EMAIL" ]; then
    fail "AUTHENTIK_USER${user_num}_EMAIL ($user_email) must not equal AUTHENTIK_BOOTSTRAP_EMAIL — this would overwrite the admin user credentials and potentially corrupt platform administration access"
  fi

  # Check if a user with this email already exists
  existing_user_response=$(authentik_api GET "/api/v3/core/users/?email=${user_email}")
  existing_user_pk=$(echo "$existing_user_response" | jq -r '.results[0].pk // empty')

  if [ -n "$existing_user_pk" ] && [ "$existing_user_pk" != "null" ]; then
    echo "  [authentik/seed] Step 12 (user${user_num}): User '$user_username' already exists (PK: $existing_user_pk), skipping creation"
    user_pk="$existing_user_pk"
    if [ -z "$user_pk" ] || [ "$user_pk" = "null" ]; then
      fail "Existing user PK for '$user_email' is empty or null. Response: $existing_user_response"
    fi
  else
    echo "  [authentik/seed] Step 12 (user${user_num}): Creating user '$user_username'..."
    create_user_payload=$(jq -n \
      --arg username "$user_username" \
      --arg email "$user_email" \
      --arg name "$user_username" \
      '{
        username: $username,
        email: $email,
        name: $name,
        is_active: true
      }')

    create_user_response=$(authentik_api POST "/api/v3/core/users/" "$create_user_payload")
    user_pk=$(echo "$create_user_response" | jq -r '.pk // empty')

    if [ -z "$user_pk" ] || [ "$user_pk" = "null" ]; then
      fail "Failed to create user '$user_username' ($user_email). Response: $create_user_response"
    fi

    echo "  [authentik/seed] Step 12 (user${user_num}): User '$user_username' created (PK: $user_pk)"
  fi

  # Set password on every run (convergence — ensures env password always takes effect)
  echo "  [authentik/seed] Step 12 (user${user_num}): Setting password for user '$user_username' (PK: $user_pk)..."
  set_password_payload=$(jq -n --arg password "$user_password" '{"password": $password}')
  set_password_response=$(authentik_api POST "/api/v3/core/users/${user_pk}/set_password/" "$set_password_payload")

  # set_password returns 204 No Content on success (empty body); non-empty body may indicate an error
  if [ -n "$set_password_response" ]; then
    echo "  [authentik/seed] Step 12 (user${user_num}): set_password response (may indicate error): $set_password_response"
  fi
  echo "  [authentik/seed] Step 12 (user${user_num}): Password set for user '$user_username'"

  # Add user to 'kosmos-users' group (idempotent — check membership first)
  users_group_detail_fresh=$(authentik_api GET "/api/v3/core/groups/${users_group_pk}/")
  is_already_member_of_users=$(echo "$users_group_detail_fresh" | jq --argjson upk "$user_pk" '.users | map(. == $upk) | any')

  if [ "$is_already_member_of_users" = "true" ]; then
    echo "  [authentik/seed] Step 12 (user${user_num}): User '$user_username' (PK: $user_pk) is already a member of 'kosmos-users', skipping add_user"
  else
    echo "  [authentik/seed] Step 12 (user${user_num}): Adding user '$user_username' (PK: $user_pk) to 'kosmos-users' group..."
    add_regular_user_payload=$(jq -n --argjson pk "$user_pk" '{"pk": $pk}')
    add_regular_user_response=$(authentik_api POST "/api/v3/core/groups/${users_group_pk}/add_user/" "$add_regular_user_payload")

    if [ -n "$add_regular_user_response" ]; then
      # 204 No Content returns empty body; non-empty body may indicate an error
      echo "  [authentik/seed] Step 12 (user${user_num}): add_user response (may indicate error): $add_regular_user_response"
    fi
    echo "  [authentik/seed] Step 12 (user${user_num}): User '$user_username' added to 'kosmos-users' group"
  fi
done

echo "  [authentik/seed] Step 12: Regular users provisioned and assigned to 'kosmos-users'"

echo "  [authentik/seed] Authentik OIDC seed complete"
