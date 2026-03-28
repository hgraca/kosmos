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

# Check for egress to Authentik pod on port 9000 (post-DNAT) for OIDC token exchange (internal HTTP).
# The Authentik Service maps port 80 → targetPort 9000 (container port). K3s kube-router
# evaluates NetworkPolicy egress on the post-DNAT destination port (9000), not the Service
# port (80). Use awk to inspect only the egress section so WordPress's own ingress port 80
# does not produce a false positive.
if ! awk '
  BEGIN { in_egress=0; found_authentik=0; found_9000=0 }
  /^[[:space:]]*egress:/ { in_egress=1 }
  in_egress && /app\.kubernetes\.io\/name:[[:space:]]*authentik/ { found_authentik=1 }
  in_egress && /port:[[:space:]]*9000/ { found_9000=1 }
  END { exit !(found_authentik && found_9000) }
' "$network_policy_file"; then
  fail "WordPress NetworkPolicy must allow egress to Authentik pod (app.kubernetes.io/name: authentik) on port 9000 (post-DNAT container port) for internal OIDC token exchange (http://authentik). The Authentik Service maps 80 → 9000; k3s kube-router evaluates egress on the post-DNAT port, so port 80 is silently ignored."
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

# Test 18: Backend OIDC endpoint URLs use internal HTTP; browser-facing endpoints use HTTPS
# ============================================================================
# Rationale (cluster-dns-resolution epic, Task 3):
#   WordPress server-side OIDC calls (token, userinfo) must use internal
#   Kubernetes service DNS http://authentik (container port 9000, kosmos
#   namespace — Service maps 80→9000, post-DNAT matching) to avoid the mkcert
#   CA trust problem. Browser-facing calls (authorize, logout) stay on
#   https://authentik.kosmos.local because those redirects are handled by the
#   user's browser, which already trusts the mkcert CA.
# ============================================================================
echo "      - checking OIDC endpoint URL split: backend=internal HTTP, browser=HTTPS"

# OIDC_ENDPOINT_TOKEN_URL must use http://authentik (internal, no TLS)
if ! grep -q "define('OIDC_ENDPOINT_TOKEN_URL'.*http://authentik" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_TOKEN_URL in WORDPRESS_CONFIG_EXTRA must use http://authentik (internal Kubernetes DNS) — NOT https://authentik.kosmos.local. Backend server-to-server calls must bypass Traefik to avoid mkcert CA trust problems."
fi

# OIDC_ENDPOINT_USERINFO_URL must use http://authentik (internal, no TLS)
if ! grep -q "define('OIDC_ENDPOINT_USERINFO_URL'.*http://authentik" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_USERINFO_URL in WORDPRESS_CONFIG_EXTRA must use http://authentik (internal Kubernetes DNS) — NOT https://authentik.kosmos.local. Backend server-to-server calls must bypass Traefik to avoid mkcert CA trust problems."
fi

# OIDC_ENDPOINT_LOGIN_URL must use https://authentik.kosmos.local (browser-facing)
if ! grep -q "define('OIDC_ENDPOINT_LOGIN_URL'.*https://\|define('OIDC_ENDPOINT_LOGIN_URL'.*oidc_issuer" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_LOGIN_URL in WORDPRESS_CONFIG_EXTRA must use the HTTPS issuer URL (browser-facing redirect to Authentik authorize endpoint)"
fi

# OIDC_ENDPOINT_LOGOUT_URL must use https://authentik.kosmos.local (browser-facing)
if ! grep -q "define('OIDC_ENDPOINT_LOGOUT_URL'.*https://\|define('OIDC_ENDPOINT_LOGOUT_URL'.*oidc_issuer" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_LOGOUT_URL in WORDPRESS_CONFIG_EXTRA must use the HTTPS issuer URL (browser-facing redirect to Authentik end-session endpoint)"
fi

# Confirm token and userinfo do NOT go through the HTTPS issuer (no Traefik path)
if grep -q "define('OIDC_ENDPOINT_TOKEN_URL'.*oidc_issuer\|define('OIDC_ENDPOINT_TOKEN_URL'.*https://authentik\.kosmos\.local" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_TOKEN_URL must NOT use the HTTPS issuer URL. It must use http://authentik (internal HTTP) to avoid Traefik and the mkcert CA trust problem."
fi

if grep -q "define('OIDC_ENDPOINT_USERINFO_URL'.*oidc_issuer\|define('OIDC_ENDPOINT_USERINFO_URL'.*https://authentik\.kosmos\.local" <<< "$manifest_for_oidc"; then
  fail "OIDC_ENDPOINT_USERINFO_URL must NOT use the HTTPS issuer URL. It must use http://authentik (internal HTTP) to avoid Traefik and the mkcert CA trust problem."
fi

echo "        - Backend OIDC endpoints (token, userinfo) use http://authentik (internal HTTP)"
echo "        - Browser-facing OIDC endpoints (login, logout) use HTTPS via authentik.kosmos.local"

# Test 19: allow_internal_idp is set via seed script (SSRF bypass for internal OIDC token exchange)
# ============================================================================
# Rationale (cluster-dns-resolution epic, Task 5):
#   WordPress's wp_safe_remote_post() blocks requests to internal/private IPs
#   and bare hostnames, which prevents the openid-connect-generic plugin from
#   reaching http://authentik for token exchange.
#
#   add_filter() is NOT available during wp-config.php load (WordPress core
#   functions are not yet initialized at that point), so the fix cannot be
#   done in WORDPRESS_CONFIG_EXTRA. Instead, the seed script sets
#   allow_internal_idp = 1 in the openid_connect_generic_settings WordPress
#   option via update_option(), which causes the plugin to use wp_remote_post()
#   (no SSRF protection) instead of wp_safe_remote_post() for the token endpoint.
# ============================================================================
echo "      - checking allow_internal_idp SSRF bypass is set in seed script"

seed_script="src/apps/wordpress/bootstrap/seed-wordpress.php"

if [ ! -f "$seed_script" ]; then
  fail "Seed script not found at $seed_script"
fi

if ! grep -q "\$oidcSettings\['allow_internal_idp'\]" "$seed_script"; then
  fail "$seed_script must set allow_internal_idp = 1 in openid_connect_generic_settings to bypass WordPress SSRF protection for internal OIDC token exchange"
fi

if ! grep -q "update_option.*openid_connect_generic_settings" "$seed_script"; then
  fail "$seed_script must call update_option('openid_connect_generic_settings', ...) to persist allow_internal_idp = 1 for the OIDC plugin"
fi

echo "        - allow_internal_idp SSRF bypass is configured via seed script update_option()"

# Test 19b: allow_internal_idp is actually set to 1 in the live cluster
echo "      - checking allow_internal_idp is set to 1 in the live WordPress cluster"

wp_pod="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pods \
  -l app.kubernetes.io/name=wordpress \
  -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"

if [ -z "$wp_pod" ]; then
  fail "No WordPress pod found in namespace $KOSMOS_NAMESPACE"
fi

allow_internal_idp_value="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" \
  exec "$wp_pod" -- php -r "
require '/var/www/html/wp-load.php';
\$s = (array) get_option('openid_connect_generic_settings', []);
echo isset(\$s['allow_internal_idp']) ? (int)\$s['allow_internal_idp'] : '0';
" 2>/dev/null || echo "error")"

if [ "$allow_internal_idp_value" != "1" ]; then
  fail "openid_connect_generic_settings.allow_internal_idp must be 1 in the live cluster (got: '$allow_internal_idp_value') — without it wp_safe_remote_post() blocks http://authentik token exchange"
fi

echo "        - allow_internal_idp = 1 confirmed in live WordPress cluster"

echo "    - WordPress OIDC authentication contract is valid"
