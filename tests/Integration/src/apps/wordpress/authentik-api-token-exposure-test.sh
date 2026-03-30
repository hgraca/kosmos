#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WORDPRESS AUTHENTIK API TOKEN EXPOSURE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress Authentik API token exposure"

manifest_file="src/apps/wordpress/k8s/wordpress.yaml"
set_secrets_script="src/apps/wordpress/scripts/set-secrets.sh"

if [ ! -f "$manifest_file" ]; then
  fail "WordPress manifest does not exist at $manifest_file"
fi

if [ ! -f "$set_secrets_script" ]; then
  fail "WordPress set-secrets script does not exist at $set_secrets_script"
fi

wp_manifest=$(cat "$manifest_file")
set_secrets_content=$(cat "$set_secrets_script")

# ============================================================================
# Test 1: set-secrets.sh validates that AUTHENTIK_BOOTSTRAP_TOKEN is set
#         so the secret creation command fails early with an actionable error
#         rather than creating a secret with an empty token value.
# ============================================================================
echo "      - it_validates_authentik_bootstrap_token_is_set_in_set_secrets"

if ! grep -q "AUTHENTIK_BOOTSTRAP_TOKEN" <<< "$set_secrets_content"; then
  fail "set-secrets.sh must reference AUTHENTIK_BOOTSTRAP_TOKEN. The script must validate that this variable is set and include it in the wordpress-oidc-credentials secret so the WordPress pod can call the Authentik REST API."
fi

echo "        - AUTHENTIK_BOOTSTRAP_TOKEN is referenced in set-secrets.sh"

# ============================================================================
# Test 2: set-secrets.sh includes AUTHENTIK_BOOTSTRAP_TOKEN as the
#         authentikApiToken key in the wordpress-oidc-credentials secret,
#         so the manifest's secretKeyRef can resolve it at pod startup.
# ============================================================================
echo "      - it_includes_authentik_bootstrap_token_in_wordpress_oidc_credentials_secret"

if ! grep -q "wordpress-oidc-credentials" <<< "$set_secrets_content"; then
  fail "set-secrets.sh must create or update the wordpress-oidc-credentials secret. This secret must include authentikApiToken so the WordPress pod can mount the Authentik API token."
fi

if ! grep -q "authentikApiToken" <<< "$set_secrets_content"; then
  fail "set-secrets.sh must include '--from-literal=authentikApiToken=...' in the wordpress-oidc-credentials secret command. Without this key, the secretKeyRef in the WordPress manifest cannot resolve the Authentik API token."
fi

echo "        - authentikApiToken key is included in the wordpress-oidc-credentials secret command"

# ============================================================================
# Test 3: The WordPress manifest defines AUTHENTIK_BOOTSTRAP_TOKEN as an
#         env var on the main wordpress container so the PHP runtime can
#         read it via getenv() inside WORDPRESS_CONFIG_EXTRA.
# ============================================================================
echo "      - it_exposes_authentik_bootstrap_token_env_var_on_wordpress_container"

if ! grep -q "AUTHENTIK_BOOTSTRAP_TOKEN" <<< "$wp_manifest"; then
  fail "WordPress manifest must define AUTHENTIK_BOOTSTRAP_TOKEN as a container env var. The main wordpress container needs this variable so WORDPRESS_CONFIG_EXTRA can bridge it to the AUTHENTIK_API_TOKEN PHP constant."
fi

echo "        - AUTHENTIK_BOOTSTRAP_TOKEN is defined as a container env var in the manifest"

# ============================================================================
# Test 4: The AUTHENTIK_BOOTSTRAP_TOKEN env var on the main wordpress container
#         reads from the wordpress-oidc-credentials secret using secretKeyRef
#         so the token is never stored in plaintext in the manifest.
#         Scoped to the containers: section (not initContainers) to confirm the
#         main container's secretKeyRef specifically.
# ============================================================================
echo "      - it_sources_authentik_bootstrap_token_from_secretkeyref"

if ! awk '
  /^      containers:/ {
    in_containers=1
    next
  }
  in_containers && /name: AUTHENTIK_BOOTSTRAP_TOKEN/ {
    found=1
    next
  }
  found && /secretKeyRef/ {
    print "secretkeyref_found"
    exit
  }
  found && /value:/ && !/secretKeyRef/ {
    exit 1
  }
  found && /- name:/ {
    found=0
  }
' <<< "$wp_manifest" | grep -q "secretkeyref_found"; then
  fail "AUTHENTIK_BOOTSTRAP_TOKEN in the WordPress manifest must use secretKeyRef (not a plain value:) on the main container. The Authentik bootstrap token is a sensitive credential and must be sourced from the wordpress-oidc-credentials secret."
fi

echo "        - AUTHENTIK_BOOTSTRAP_TOKEN uses secretKeyRef (not a plain value:)"

# ============================================================================
# Test 5: The AUTHENTIK_BOOTSTRAP_TOKEN secretKeyRef on the main wordpress
#         container references the wordpress-oidc-credentials secret by name,
#         keeping all OIDC-related credentials in a single secret.
#         Scoped to the containers: section (not initContainers) to confirm the
#         main container's secretKeyRef specifically.
# ============================================================================
echo "      - it_references_wordpress_oidc_credentials_secret_for_authentik_bootstrap_token"

if ! awk '
  /^      containers:/ {
    in_containers=1
    next
  }
  in_containers && /name: AUTHENTIK_BOOTSTRAP_TOKEN/ {
    found=1
    depth=0
    next
  }
  found {
    depth++
    if (/name: wordpress-oidc-credentials/) {
      print "secret_name_found"
      exit
    }
    if (depth > 5) {
      exit 1
    }
  }
' <<< "$wp_manifest" | grep -q "secret_name_found"; then
  fail "The secretKeyRef for AUTHENTIK_BOOTSTRAP_TOKEN on the main container must reference 'name: wordpress-oidc-credentials'. All OIDC-related credentials for WordPress must reside in this single secret."
fi

echo "        - secretKeyRef for AUTHENTIK_BOOTSTRAP_TOKEN names the wordpress-oidc-credentials secret"

# ============================================================================
# Test 6: The AUTHENTIK_BOOTSTRAP_TOKEN secretKeyRef on the main wordpress
#         container uses the key authentikApiToken, matching the key name added
#         to the secret by set-secrets.sh.
#         Scoped to the containers: section (not initContainers) to confirm the
#         main container's secretKeyRef specifically.
# ============================================================================
echo "      - it_uses_authentik_api_token_key_in_secretkeyref"

if ! awk '
  /^      containers:/ {
    in_containers=1
    next
  }
  in_containers && /name: AUTHENTIK_BOOTSTRAP_TOKEN/ {
    found=1
    depth=0
    next
  }
  found {
    depth++
    if (/key: authentikApiToken/) {
      print "key_found"
      exit
    }
    if (depth > 5) {
      exit 1
    }
  }
' <<< "$wp_manifest" | grep -q "key_found"; then
  fail "The secretKeyRef for AUTHENTIK_BOOTSTRAP_TOKEN on the main container must use 'key: authentikApiToken'. This key must match the '--from-literal=authentikApiToken=...' value written by set-secrets.sh."
fi

echo "        - secretKeyRef for AUTHENTIK_BOOTSTRAP_TOKEN uses key: authentikApiToken"

# ============================================================================
# Test 7: WORDPRESS_CONFIG_EXTRA defines the AUTHENTIK_API_TOKEN PHP constant
#         bridging it from getenv('AUTHENTIK_BOOTSTRAP_TOKEN') so the
#         mu-plugin can call the Authentik REST API without reading env vars
#         directly at call time.
# ============================================================================
echo "      - it_defines_authentik_api_token_php_constant_in_config_extra"

if ! grep -q "define('AUTHENTIK_API_TOKEN'" <<< "$wp_manifest"; then
  fail "WORDPRESS_CONFIG_EXTRA in $manifest_file must define the PHP constant AUTHENTIK_API_TOKEN using define('AUTHENTIK_API_TOKEN', getenv('AUTHENTIK_BOOTSTRAP_TOKEN') ?: ''). This constant is used by the mu-plugin to authenticate calls to the Authentik REST API."
fi

echo "        - AUTHENTIK_API_TOKEN PHP constant is defined in WORDPRESS_CONFIG_EXTRA"

# ============================================================================
# Test 8: The AUTHENTIK_API_TOKEN constant is sourced from
#         getenv('AUTHENTIK_BOOTSTRAP_TOKEN') so the PHP constant accurately
#         reflects the runtime env var value injected by the secretKeyRef.
# ============================================================================
echo "      - it_sources_authentik_api_token_constant_from_getenv_authentik_bootstrap_token"

if ! grep -q "getenv('AUTHENTIK_BOOTSTRAP_TOKEN')" <<< "$wp_manifest"; then
  fail "The AUTHENTIK_API_TOKEN constant in WORDPRESS_CONFIG_EXTRA must be sourced from getenv('AUTHENTIK_BOOTSTRAP_TOKEN'). Found the constant definition but not the expected getenv() call."
fi

echo "        - AUTHENTIK_API_TOKEN PHP constant is sourced from getenv('AUTHENTIK_BOOTSTRAP_TOKEN')"

# ============================================================================
# Test 9: The validate-oidc initContainer references AUTHENTIK_BOOTSTRAP_TOKEN
#         in its validation commands so that a missing token causes the pod to
#         fail at startup rather than silently at runtime when registration is
#         first triggered.
# ============================================================================
echo "      - it_validates_authentik_bootstrap_token_in_validate_oidc_initcontainer"

# We verify that within the validate-oidc initContainer block AUTHENTIK_BOOTSTRAP_TOKEN
# is referenced. We extract the validate-oidc section (from its name marker to the next
# container name marker or end of initContainers block) and search within it.
if ! awk '
  /name: validate-oidc/ {
    in_block=1
    next
  }
  in_block && /- name: [a-z]/ && !/validate-oidc/ {
    exit
  }
  in_block && /AUTHENTIK_BOOTSTRAP_TOKEN/ {
    print "found"
    exit
  }
' <<< "$wp_manifest" | grep -q "found"; then
  fail "The validate-oidc initContainer in $manifest_file must reference AUTHENTIK_BOOTSTRAP_TOKEN in its validation commands. A startup-time check prevents silent runtime failures when the Authentik API token is not available to the mu-plugin."
fi

echo "        - validate-oidc initContainer references AUTHENTIK_BOOTSTRAP_TOKEN"

# ============================================================================
# Test 10: The validate-oidc initContainer has a secretKeyRef env mapping for
#          AUTHENTIK_BOOTSTRAP_TOKEN using the key authentikApiToken, so the
#          shell validation command actually receives a non-empty value at
#          startup rather than silently testing an empty variable.
# ============================================================================
echo "      - it_has_secretkeyref_env_mapping_for_authentik_bootstrap_token_in_validate_oidc"

# Extract only the validate-oidc initContainer's env: block by finding the
# validate-oidc name marker and stopping at the next sibling container name
# marker or the containers: keyword (which marks the end of initContainers).
validate_oidc_section=$(awk '
  /name: validate-oidc/ {
    in_block=1
    next
  }
  in_block && /- name: [a-z]/ && !/validate-oidc/ {
    exit
  }
  in_block && /^      containers:/ {
    exit
  }
  in_block {
    print
  }
' <<< "$wp_manifest")

if ! grep -q "AUTHENTIK_BOOTSTRAP_TOKEN" <<< "$validate_oidc_section"; then
  fail "The validate-oidc initContainer's env: block in $manifest_file must define AUTHENTIK_BOOTSTRAP_TOKEN. Without this env mapping the shell 'if [ -z \"\$AUTHENTIK_BOOTSTRAP_TOKEN\" ]' check is a no-op (variable is always empty)."
fi

if ! grep -q "authentikApiToken" <<< "$validate_oidc_section"; then
  fail "The validate-oidc initContainer's env: block in $manifest_file must use 'key: authentikApiToken' in its secretKeyRef for AUTHENTIK_BOOTSTRAP_TOKEN. This key must match the '--from-literal=authentikApiToken=...' written by set-secrets.sh."
fi

echo "        - validate-oidc initContainer env: block has AUTHENTIK_BOOTSTRAP_TOKEN secretKeyRef with key authentikApiToken"

echo "    - WordPress Authentik API token exposure is valid"
