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
# Helper: authenticated API call
# Usage: authentik_api <METHOD> <path> [json-data]
# Path must start with /api/v3/ e.g. /api/v3/providers/oauth2/
# ============================================================================
authentik_api() {
  local method="$1"
  local path="$2"
  local data="${3:-}"

  local curl_args=(
    --silent
    --fail-with-body
    --header "Authorization: Bearer ${AUTHENTIK_BOOTSTRAP_TOKEN}"
    --header "Content-Type: application/json"
    --header "Accept: application/json"
  )

  if [ "$method" = "POST" ] && [ -n "$data" ]; then
    curl_args+=(--data "$data")
  fi

  curl "${curl_args[@]}" --request "$method" "${AUTHENTIK_BASE_URL}${path}"
}

# ============================================================================
# Step 1: Get authorization flow UUID
# ============================================================================
echo "  [authentik/seed] Step 1: Looking up default-authorization-flow..."
auth_flow_response=$(authentik_api GET "/api/v3/flows/instances/?slug=default-authorization-flow")
auth_flow_pk=$(echo "$auth_flow_response" | jq -r '.results[0].pk // empty')

if [ -z "$auth_flow_pk" ]; then
  fail "Could not find authorization flow with slug 'default-authorization-flow'. Response: $auth_flow_response"
fi

echo "  [authentik/seed] Authorization flow PK: $auth_flow_pk"

# ============================================================================
# Step 2: Get invalidation flow UUID (optional)
# ============================================================================
echo "  [authentik/seed] Step 2: Looking up default-provider-invalidation-flow..."
invalidation_flow_response=$(authentik_api GET "/api/v3/flows/instances/?slug=default-provider-invalidation-flow")
invalidation_flow_count=$(echo "$invalidation_flow_response" | jq '.results | length')
invalidation_flow_pk=""

if [ "$invalidation_flow_count" -eq 0 ]; then
  echo "  [authentik/seed] WARNING: default-provider-invalidation-flow not found, proceeding without invalidation_flow"
else
  invalidation_flow_pk=$(echo "$invalidation_flow_response" | jq -r '.results[0].pk')
  echo "  [authentik/seed] Invalidation flow PK: $invalidation_flow_pk"
fi

# ============================================================================
# Step 3: Get OIDC scope property_mappings (openid, email, profile)
#         Endpoint: /api/v3/propertymappings/scope/
#         Filter by scope_name to retrieve UUIDs for token claims
# ============================================================================
echo "  [authentik/seed] Step 3: Looking up OIDC scope property mappings..."
scope_response=$(authentik_api GET "/api/v3/propertymappings/scope/?scope_name__in=openid,email,profile")
scope_count=$(echo "$scope_response" | jq '.results | length')

if [ "$scope_count" -lt 3 ]; then
  fail "Expected at least 3 scope property mappings (openid, email, profile) but found $scope_count. Response: $scope_response"
fi

scope_uuids=$(echo "$scope_response" | jq '[.results[].pk]')
echo "  [authentik/seed] Scope property mappings found: $scope_count (UUIDs: $scope_uuids)"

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

  # Both redirect URIs are required: kosmos.local for direct access and
  # www.kosmos.local because WordPress siteurl is www.kosmos.local and the
  # openid-connect-generic plugin derives redirect_uri from admin_url().
  # The action name uses hyphens (openid-connect-authorize) as registered
  # by the openid-connect-generic plugin's AJAX handler — NOT underscores.
  redirect_uris=$'https://kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize\nhttps://www.kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize'

  if [ -n "$invalidation_flow_pk" ]; then
    provider_payload=$(jq -n \
      --arg name "wordpress" \
      --arg auth_flow "$auth_flow_pk" \
      --arg inv_flow "$invalidation_flow_pk" \
      --arg client_type "confidential" \
      --arg client_id "$WORDPRESS_OIDC_CLIENT_ID" \
      --arg client_secret "$WORDPRESS_OIDC_CLIENT_SECRET" \
      --arg redirect_uris "$redirect_uris" \
      --argjson property_mappings "$scope_uuids" \
      '{
        name: $name,
        authorization_flow: $auth_flow,
        invalidation_flow: $inv_flow,
        client_type: $client_type,
        client_id: $client_id,
        client_secret: $client_secret,
        redirect_uris: $redirect_uris,
        property_mappings: $property_mappings
      }')
  else
    provider_payload=$(jq -n \
      --arg name "wordpress" \
      --arg auth_flow "$auth_flow_pk" \
      --arg client_type "confidential" \
      --arg client_id "$WORDPRESS_OIDC_CLIENT_ID" \
      --arg client_secret "$WORDPRESS_OIDC_CLIENT_SECRET" \
      --arg redirect_uris "$redirect_uris" \
      --argjson property_mappings "$scope_uuids" \
      '{
        name: $name,
        authorization_flow: $auth_flow,
        client_type: $client_type,
        client_id: $client_id,
        client_secret: $client_secret,
        redirect_uris: $redirect_uris,
        property_mappings: $property_mappings
      }')
  fi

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

echo "  [authentik/seed] Authentik OIDC seed complete"
