#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "WORDPRESS OIDC CONTRACT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress OIDC authentication contract"

# Test 1: OIDC environment variables exist in manifest
echo "      - checking WordPress OIDC runtime configuration"
if [ ! -f "src/apps/wordpress/k8s/wordpress.yaml" ]; then
  fail "WordPress manifest does not exist at src/apps/wordpress/k8s/wordpress.yaml"
fi

# Check for OIDC env vars in manifest
wp_manifest=$(cat src/apps/wordpress/k8s/wordpress.yaml)

# Required OIDC settings: issuer/authority, client ID, client secret, post-auth redirect
required_oidc_envs=(
  "WORDPRESS_OIDC_ISSUER"
  "WORDPRESS_OIDC_CLIENT_ID"
  "WORDPRESS_OIDC_CLIENT_SECRET"
  "WORDPRESS_OIDC_REDIRECT_URL"
)

for oidc_env in "${required_oidc_envs[@]}"; do
  if ! grep -q "$oidc_env" <<< "$wp_manifest"; then
    fail "Missing required OIDC environment variable in WordPress manifest: $oidc_env"
  fi
done

# Test 2: OIDC settings sourced from secrets (not hardcoded)
echo "      - checking OIDC settings are secret-backed"
# OIDC settings should reference secrets, not hardcoded values
if grep -q "WORDPRESS_OIDC_CLIENT_SECRET.*value:" <<< "$wp_manifest"; then
  fail "OIDC client secret appears to be hardcoded in manifest, should use secretRef"
fi

# Must have secretRef for sensitive OIDC settings
if ! grep -q "secretRef.*wordpress-oidc-credentials" <<< "$wp_manifest"; then
  fail "OIDC credentials are not sourced from secret (wordpress-oidc-credentials)"
fi

# Test 3: OIDC validation - initContainer or startup validation
echo "      - checking OIDC validation mechanism exists"
# Check for initContainer that validates OIDC settings
if ! grep -q "initContainer" <<< "$wp_manifest"; then
  fail "WordPress manifest is missing initContainer for OIDC validation"
fi

# Verify the initContainer validates required OIDC settings
if ! grep -q "WORDPRESS_OIDC_ISSUER" <<< "$wp_manifest"; then
  fail "OIDC validation initContainer should check WORDPRESS_OIDC_ISSUER"
fi

# Test 4: Non-root user (UID 33 for www-data)
echo "      - checking non-root user configuration"
if ! grep -q "runAsUser: 33" <<< "$wp_manifest"; then
  fail "WordPress container must run as non-root user (UID 33)"
fi

# Test 5: Capabilities dropped and security hardening
echo "      - checking security hardening (capabilities, read-only)"
if ! grep -q "drop:" <<< "$wp_manifest"; then
  fail "WordPress container must drop capabilities"
fi

# Check read-only root filesystem where possible
if ! grep -q "readOnlyRootFilesystem:" <<< "$wp_manifest"; then
  fail "WordPress container should use readOnlyRootFilesystem where possible"
fi

# Test 6: Resource limits and healthchecks (should already exist)
echo "      - checking resource limits and healthchecks"
if ! grep -q "resources:" <<< "$wp_manifest"; then
  fail "WordPress deployment must define resource limits"
fi
if ! grep -q "livenessProbe:" <<< "$wp_manifest"; then
  fail "WordPress deployment must define livenessProbe"
fi
if ! grep -q "readinessProbe:" <<< "$wp_manifest"; then
  fail "WordPress deployment must define readinessProbe"
fi
if ! grep -q "startupProbe:" <<< "$wp_manifest"; then
  fail "WordPress deployment must define startupProbe"
fi

# Test 7: NetworkPolicy for deny-by-default
echo "      - checking NetworkPolicy enforcement"
network_policy_file="src/apps/wordpress/k8s/network-policy.yaml"
if [ ! -f "$network_policy_file" ]; then
  fail "WordPress NetworkPolicy does not exist at $network_policy_file"
fi

wp_network_policy=$(cat "$network_policy_file")

# Check for deny-all policy
if ! grep -q "default-deny" <<< "$wp_network_policy"; then
  fail "WordPress NetworkPolicy must include a default-deny rule"
fi

# Check for ingress from Traefik (app_net) on port 80
if ! grep -q "ingress" <<< "$wp_network_policy"; then
  fail "WordPress NetworkPolicy must define ingress rules"
fi

# Check for egress to MariaDB (data_net:3306)
if ! grep -q "3306" <<< "$wp_network_policy"; then
  fail "WordPress NetworkPolicy must allow egress to MariaDB on port 3306"
fi

# Check for egress to Valkey (data_net:6379)
if ! grep -q "6379" <<< "$wp_network_policy"; then
  fail "WordPress NetworkPolicy must allow egress to Valkey on port 6379"
fi

# Check for egress to Traefik (kube-system:8443) for OIDC token exchange via HTTPS.
# OIDC token exchange now routes through Traefik HTTPS to ensure the JWT iss claim
# matches OIDC_ISSUER (https://authentik.kosmos.local/) for RP-initiated logout.
# The Traefik Service maps port 443 → targetPort 8443; k3s kube-router evaluates
# NetworkPolicy egress on the post-DNAT port (8443), not the Service port (443).
if ! awk '
  BEGIN { in_egress=0; found_kube_system=0; found_8443=0 }
  /^[[:space:]]*egress:/ { in_egress=1 }
  in_egress && /kubernetes\.io\/metadata\.name:[[:space:]]*kube-system/ { found_kube_system=1 }
  in_egress && /port:[[:space:]]*8443/ { found_8443=1 }
  END { exit !(found_kube_system && found_8443) }
' "$network_policy_file"; then
  fail "WordPress NetworkPolicy must allow egress to kube-system namespace (Traefik) on port 8443 (post-DNAT Traefik websecure). OIDC token exchange routes through Traefik HTTPS so JWT iss=https://authentik.kosmos.local/ matches OIDC_ISSUER. The Traefik Service maps 443 → 8443; k3s kube-router evaluates egress on post-DNAT port 8443."
fi

# Check for DNS (port 53)
if ! grep -q "53" <<< "$wp_network_policy"; then
  fail "WordPress NetworkPolicy must allow DNS egress on port 53"
fi

# Test 8: OIDC credentials in make creds output
echo "      - checking OIDC credentials in consolidated creds"
consolidated_script="src/scripts/show-credentials.sh"
if [ ! -f "$consolidated_script" ]; then
  fail "Consolidated credentials script does not exist"
fi

creds_content=$(cat "$consolidated_script")

# Check for OIDC secret reference
if ! grep -q "wordpress-oidc-credentials" <<< "$creds_content"; then
  fail "Consolidated creds script must reference wordpress-oidc-credentials"
fi

# Check for OIDC env fallback variables
oidc_fallback_vars=(
  "WORDPRESS_OIDC_ISSUER"
  "WORDPRESS_OIDC_CLIENT_ID"
  "WORDPRESS_OIDC_CLIENT_SECRET"
)

for var in "${oidc_fallback_vars[@]}"; do
  if ! grep -q "$var" <<< "$creds_content"; then
    fail "Consolidated creds script must include env fallback for: $var"
  fi
done

# Test 9: OIDC plugin artifact management
echo "      - checking OIDC plugin artifact"
oidc_artifact="src/apps/wordpress/artifacts/daggerhart-openid-connect-generic.3.11.3.zip"
if [ ! -f "$oidc_artifact" ]; then
  fail "OIDC plugin artifact does not exist at $oidc_artifact"
fi

# Check refresh script handles OIDC plugin
refresh_script="src/apps/wordpress/scripts/refresh-artifacts.sh"
if [ -f "$refresh_script" ]; then
  refresh_content=$(cat "$refresh_script")
  if ! grep -q "openid-connect-generic" <<< "$refresh_content"; then
    fail "Refresh script must handle OIDC plugin artifact"
  fi
fi

# Test 10: WordPress bootstrap behavior preserved
echo "      - checking WordPress bootstrap behavior"
bootstrap_script="src/apps/wordpress/bootstrap/seed-wordpress.php"
if [ -f "$bootstrap_script" ]; then
  bootstrap_content=$(cat "$bootstrap_script")
  # Should still use local artifacts
  if ! grep -q "ARTIFACTS_DIR" <<< "$bootstrap_content"; then
    fail "WordPress bootstrap should reference ARTIFACTS_DIR for local artifacts"
  fi
fi

# Test 11: Verify OIDC secret creation in set-secrets.sh
echo "      - checking OIDC secret creation"
set_secrets_script="src/apps/wordpress/scripts/set-secrets.sh"
if [ -f "$set_secrets_script" ]; then
  secrets_content=$(cat "$set_secrets_script")
  if ! grep -q "wordpress-oidc-credentials" <<< "$secrets_content"; then
    fail "set-secrets.sh must create wordpress-oidc-credentials secret"
  fi
fi

# Test 12: OIDC PHP constants bridge in WORDPRESS_CONFIG_EXTRA
echo "      - checking OIDC PHP constants bridge in WORDPRESS_CONFIG_EXTRA"
# The WORDPRESS_CONFIG_EXTRA block must define PHP constants that the
# daggerhart-openid-connect-generic plugin reads at runtime.
# Without these define() calls the plugin has no IdP config at all.
manifest_file="src/apps/wordpress/k8s/wordpress.yaml"
manifest_for_oidc=$(cat "$manifest_file")

oidc_php_constants=(
  "OIDC_CLIENT_ID"
  "OIDC_ENDPOINT_LOGIN_URL"
  "OIDC_ENDPOINT_TOKEN_URL"
  "OIDC_ENDPOINT_USERINFO_URL"
  "OIDC_ENDPOINT_JWKS_URL"
  "OIDC_CLIENT_SCOPE"
)

for constant in "${oidc_php_constants[@]}"; do
  if ! grep -q "define('${constant}'" <<< "$manifest_for_oidc"; then
    fail "WORDPRESS_CONFIG_EXTRA in wordpress.yaml is missing PHP constant definition: define('${constant}', ...)"
  fi
done

echo "        - All required OIDC PHP constants are defined in WORDPRESS_CONFIG_EXTRA"

# Test 13: OIDC endpoint URLs use Authentik-specific pattern /application/o/
echo "      - checking OIDC endpoint URLs use Authentik-specific pattern"
# Authentik uses /application/o/ paths; Keycloak uses /protocol/openid-connect/
# The endpoints must NOT use Keycloak patterns
if grep -q "protocol/openid-connect" <<< "$manifest_for_oidc"; then
  fail "OIDC endpoint URLs use Keycloak pattern (/protocol/openid-connect/). Must use Authentik pattern (/application/o/)"
fi

# All three endpoint URLs (login, token, userinfo) must reference the Authentik path pattern
if ! grep -q "/application/o/" <<< "$manifest_for_oidc"; then
  fail "OIDC endpoint URLs must use Authentik-specific pattern (/application/o/)"
fi

echo "        - OIDC endpoint URLs use Authentik-specific pattern (/application/o/)"

# Test 14: fix-permissions initContainer exists
echo "      - checking fix-permissions initContainer exists"
if ! grep -q "name: fix-permissions" <<< "$wp_manifest"; then
  fail "WordPress manifest must contain an initContainer named 'fix-permissions' to chown the PVC before non-root container starts"
fi

# Test 15: fix-permissions runs before validate-oidc (ordering matters for execution)
echo "      - checking fix-permissions runs before validate-oidc"
fix_perms_pos=$(grep -n "name: fix-permissions" <<< "$wp_manifest" | head -1 | cut -d: -f1)
validate_oidc_pos=$(grep -n "name: validate-oidc" <<< "$wp_manifest" | head -1 | cut -d: -f1)
if [ -z "$fix_perms_pos" ]; then
  fail "fix-permissions initContainer not found in manifest"
fi
if [ -z "$validate_oidc_pos" ]; then
  fail "validate-oidc initContainer not found in manifest"
fi
if [ "$fix_perms_pos" -ge "$validate_oidc_pos" ]; then
  fail "fix-permissions initContainer (line $fix_perms_pos) must appear BEFORE validate-oidc (line $validate_oidc_pos) in the manifest"
fi

# Test 16: fix-permissions mounts wordpress-data volume
echo "      - checking fix-permissions mounts wordpress-data volume"
# Extract the fix-permissions initContainer block (lines from its name up to the next initContainer or containers section)
fix_perms_block=$(awk '/name: fix-permissions/,/name: validate-oidc/' <<< "$wp_manifest")
if ! grep -q "wordpress-data" <<< "$fix_perms_block"; then
  fail "fix-permissions initContainer must mount the 'wordpress-data' volume to chown the PVC data"
fi

# Test 17: fix-permissions has resource limits defined
echo "      - checking fix-permissions has resource limits"
if ! grep -q "resources:" <<< "$fix_perms_block"; then
  fail "fix-permissions initContainer must define resource limits"
fi

# Test 18: All OIDC endpoint URLs use the external HTTPS issuer URL, and mkcert-ca is mounted
# ============================================================================
# Rationale (cluster-dns-resolution epic, Task 8 — HTTPS through Traefik):
#   WordPress backend server-to-server OIDC calls (token, userinfo) now use the
#   external HTTPS URL (https://authentik.kosmos.local/...). This ensures:
#   1. The JWT iss claim = https://authentik.kosmos.local/ (matches OIDC_ISSUER)
#   2. Authentik's id_token_hint validation during RP-initiated logout succeeds
#
#   The mkcert CA cert is mounted into the WordPress pod via the mkcert-ca ConfigMap.
#   The seed script appends this CA cert to wp-includes/certificates/ca-bundle.crt
#   so WordPress's WP_Http_Curl trusts TLS connections to authentik.kosmos.local.
#   NOTE: CURL_CA_BUNDLE env var does NOT affect PHP cURL — WordPress's WP_Http_Curl
#   explicitly overrides CURLOPT_CAINFO with its own ca-bundle.crt path.
#
#   All endpoints (login, token, userinfo, logout) use $oidc_issuer which
#   resolves to https://authentik.kosmos.local.
# ============================================================================
echo "      - checking OIDC endpoint URLs all use the external HTTPS issuer URL"

# OIDC_ENDPOINT_TOKEN_URL must use $oidc_issuer (resolves to https://authentik.kosmos.local/...)
if ! grep -q "define('OIDC_ENDPOINT_TOKEN_URL'.*oidc_issuer\|define('OIDC_ENDPOINT_TOKEN_URL'.*https://authentik\.kosmos\.local" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_TOKEN_URL in WORDPRESS_CONFIG_EXTRA must use the HTTPS issuer URL (\$oidc_issuer) to ensure JWT iss=https://authentik.kosmos.local/ for RP-initiated logout. The mkcert CA is mounted via mkcert-ca ConfigMap and appended to ca-bundle.crt by seed.sh."
fi

# OIDC_ENDPOINT_USERINFO_URL must use $oidc_issuer (resolves to https://authentik.kosmos.local/...)
if ! grep -q "define('OIDC_ENDPOINT_USERINFO_URL'.*oidc_issuer\|define('OIDC_ENDPOINT_USERINFO_URL'.*https://authentik\.kosmos\.local" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_USERINFO_URL in WORDPRESS_CONFIG_EXTRA must use the HTTPS issuer URL (\$oidc_issuer) for consistency with token exchange."
fi

# Confirm token and userinfo do NOT use internal http://authentik (old path)
if grep -q "define('OIDC_ENDPOINT_TOKEN_URL'.*http://authentik" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_TOKEN_URL must NOT use http://authentik (internal HTTP). It must use the HTTPS issuer URL (\$oidc_issuer = https://authentik.kosmos.local) so the JWT iss matches OIDC_ISSUER for RP-initiated logout."
fi

if grep -q "define('OIDC_ENDPOINT_USERINFO_URL'.*http://authentik" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_USERINFO_URL must NOT use http://authentik (internal HTTP). It must use the HTTPS issuer URL (\$oidc_issuer = https://authentik.kosmos.local)."
fi

# OIDC_ENDPOINT_LOGIN_URL must use https:// (browser-facing)
if ! grep -q "define('OIDC_ENDPOINT_LOGIN_URL'.*https://\|define('OIDC_ENDPOINT_LOGIN_URL'.*oidc_issuer" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_LOGIN_URL in WORDPRESS_CONFIG_EXTRA must use the HTTPS issuer URL (browser-facing redirect to Authentik authorize endpoint)"
fi

# OIDC_ENDPOINT_LOGOUT_URL must use https:// (browser-facing)
if ! grep -q "define('OIDC_ENDPOINT_LOGOUT_URL'.*https://\|define('OIDC_ENDPOINT_LOGOUT_URL'.*oidc_issuer" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_LOGOUT_URL in WORDPRESS_CONFIG_EXTRA must use the HTTPS issuer URL (browser-facing redirect to Authentik end-session endpoint)"
fi

# mkcert-ca ConfigMap must be mounted.
# The seed script appends this CA cert to wp-includes/certificates/ca-bundle.crt so
# WordPress's WP_Http_Curl (which explicitly sets CURLOPT_CAINFO) trusts the mkcert-signed
# TLS certificate used by Traefik. CURL_CA_BUNDLE is NOT used — it only affects the curl
# CLI, not PHP cURL extensions.
if ! grep -q "mkcert-ca" <<< "$manifest_for_oidc"; then
  fail "WordPress manifest must mount the mkcert-ca ConfigMap as a volume. The seed script appends the mkcert root CA to wp-includes/certificates/ca-bundle.crt so WordPress's WP_Http_Curl trusts TLS connections to authentik.kosmos.local through Traefik."
fi

echo "        - All OIDC endpoint URLs use the external HTTPS issuer URL"
echo "        - mkcert-ca ConfigMap is mounted (for seed-time CA append to ca-bundle.crt)"

# Test 19: OIDC_CLIENT_SCOPE includes 'groups'
# ============================================================================
# Rationale (admin-superuser-role epic, Task 2):
#   WordPress must request the 'groups' scope in OIDC token claims so that
#   Authentik includes the 'groups' claim in the token. Without this scope,
#   the token will not carry group membership information and the role-mapping
#   mu-plugin (Task 3) cannot determine whether the logged-in user is a member
#   of 'kosmos-admins'.
#
#   The backlog requires OIDC_CLIENT_SCOPE to be updated from
#   'openid email profile' to 'openid email profile groups'.
#   ARCH-2026-03-29-001 §Task2, point 7: wordpress.yaml line with OIDC_CLIENT_SCOPE.
# ============================================================================
echo "      - it_requests_groups_in_oidc_client_scope"

if ! grep -q "define('OIDC_CLIENT_SCOPE'.*groups\|OIDC_CLIENT_SCOPE.*openid email profile groups" <<< "$manifest_for_oidc"; then
  fail "WORDPRESS_CONFIG_EXTRA in src/apps/wordpress/k8s/wordpress.yaml must set OIDC_CLIENT_SCOPE to 'openid email profile groups'. Currently it only includes 'openid email profile'. The 'groups' scope is required so Authentik includes the groups claim in the OIDC token, enabling group-to-role mapping in Task 3."
fi

echo "        - OIDC_CLIENT_SCOPE includes 'groups' (openid email profile groups)"

echo "    - WordPress OIDC authentication contract is valid"
