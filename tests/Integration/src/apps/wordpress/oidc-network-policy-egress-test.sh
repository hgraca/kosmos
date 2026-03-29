#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WORDPRESS OIDC NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating WordPress network policy egress for OIDC token exchange"

NETWORK_POLICY_FILE="src/apps/wordpress/k8s/network-policy.yaml"

if [ ! -f "$NETWORK_POLICY_FILE" ]; then
  fail "WordPress network policy manifest does not exist: $NETWORK_POLICY_FILE"
fi

np_content=$(cat "$NETWORK_POLICY_FILE")

# ============================================================================
# Test 1: The OIDC token exchange egress rule targets Traefik in kube-system
#         on port 8443 (post-DNAT container port).
#
# Rationale (cluster-dns-resolution epic, Task 8 — HTTPS through Traefik):
#   WordPress backend server-to-server OIDC calls (token, userinfo) use the
#   external HTTPS URL (https://authentik.kosmos.local/...). This ensures the
#   JWT iss claim = https://authentik.kosmos.local/, which matches OIDC_ISSUER
#   and satisfies Authentik's id_token_hint validation during RP-initiated logout.
#
#   The TLS certificate (mkcert) is trusted by mounting the mkcert CA into the
#   WordPress pod via the mkcert-ca ConfigMap and setting CURL_CA_BUNDLE.
#
#   WHY port 8443 and not port 443:
#   K3s kube-router evaluates NetworkPolicy egress port matching on the
#   **post-DNAT destination port**, not the Kubernetes Service port.
#   The Traefik Service maps port 443 → targetPort 8443 (the container's
#   actual websecure listening port). After DNAT, the packet's destination port
#   is 8443, so the egress rule must allow port 8443 — allowing port 443 is
#   silently ignored by kube-router.
#
#   The OIDC token exchange (POST /application/o/token/) goes:
#     WordPress pod → Traefik Service (kube-system:443) --DNAT--> Traefik pod (:8443)
#                   → Authentik Service (kosmos:80) --DNAT--> Authentik pod (:9000)
# ============================================================================
echo "      - checking egress rule targets Traefik (kube-system namespace) on port 8443 (post-DNAT) for OIDC token exchange"

# The policy must allow egress to kube-system namespace on port 8443.
if ! awk '
  BEGIN { in_egress=0; found_kube_system=0; found_8443=0 }
  /^[[:space:]]*egress:/ { in_egress=1 }
  in_egress && /kubernetes\.io\/metadata\.name:[[:space:]]*kube-system/ { found_kube_system=1 }
  in_egress && /port:[[:space:]]*8443/ { found_8443=1 }
  END { exit !(found_kube_system && found_8443) }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy must have an egress rule targeting kube-system namespace on port 8443 (post-DNAT). OIDC token exchange (POST /application/o/token/) goes through Traefik HTTPS. The Traefik Service maps port 443 → targetPort 8443; k3s kube-router evaluates egress on the post-DNAT port (8443), so port 443 is silently ignored."
fi

echo "        - egress rule for kube-system on port 8443 (post-DNAT Traefik websecure) is present"

# ============================================================================
# Test 2: The egress rule for OIDC must NOT use http://authentik (internal pod
#         port 9000 path). Backend OIDC calls now go through Traefik HTTPS to
#         obtain the correct JWT iss (https://authentik.kosmos.local/) needed
#         for RP-initiated logout id_token_hint validation.
# ============================================================================
echo "      - checking that egress rule does NOT target Authentik pod directly on port 9000 for OIDC"

# The direct pod-to-pod path (port 9000) was used when backend OIDC calls went
# via http://authentik (internal HTTP). Now that backend calls use HTTPS through
# Traefik, this direct rule is removed.
if awk '
  BEGIN {
    in_egress          = 0
    in_rule            = 0
    saw_authentik      = 0
    saw_9000           = 0
    found_bad_rule     = 0
  }

  # Enter the top-level egress section
  /^[[:space:]]*egress:/ { in_egress = 1; next }

  in_egress {
    # A new rule starts with "- to:" at the first list level
    if ($0 ~ /^[[:space:]]*-[[:space:]]*to:/) {
      # If we just finished a previous rule, check if it was bad
      if (in_rule && saw_authentik && saw_9000) {
        found_bad_rule = 1
      }
      # Reset for new rule
      in_rule       = 1
      saw_authentik = 0
      saw_9000      = 0
      next
    }

    if (in_rule) {
      if ($0 ~ /app\.kubernetes\.io\/name:[[:space:]]*authentik/) {
        saw_authentik = 1
      }
      if ($0 ~ /port:[[:space:]]*9000/) {
        saw_9000 = 1
      }
    }
  }

  END {
    # Check the last rule
    if (in_rule && saw_authentik && saw_9000) {
      found_bad_rule = 1
    }
    exit !found_bad_rule
  }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy still has an egress rule targeting the Authentik pod directly on port 9000. This was the old internal HTTP path (http://authentik). Backend OIDC calls now use HTTPS through Traefik (kube-system:8443) so the JWT iss matches OIDC_ISSUER for RP-initiated logout. Remove the direct Authentik pod:9000 egress rule."
fi

echo "        - no egress rule targeting Authentik pod directly on port 9000 (old internal HTTP path correctly removed)"

# ============================================================================
# Test 3: The DNS egress rule allows WordPress to resolve hostnames.
#         CoreDNS (kube-system) resolves authentik.kosmos.local → Traefik ClusterIP.
# ============================================================================
echo "      - checking that DNS egress rule is present for hostname resolution"

if ! grep -q "port:[[:space:]]*53" "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy must have a DNS egress rule (port 53) for hostname resolution"
fi

echo "        - DNS egress rule (port 53) is present"

# ============================================================================
# Test 4: Authentik NetworkPolicy permits Traefik ingress on port 9000.
#
# Rationale: WordPress now routes OIDC token exchange through Traefik HTTPS.
#   Traefik proxies the request to Authentik's backend Service (port 9000).
#   Authentik has a deny-by-default NetworkPolicy, so it must explicitly allow
#   ingress from kube-system (Traefik) on port 9000. This is the existing rule
#   and must not be removed.
# ============================================================================
echo "      - checking Authentik NetworkPolicy allows ingress from Traefik (kube-system) on port 9000"

AUTHENTIK_NETWORK_POLICY_FILE="src/apps/authentik/k8s/network-policy.yaml"

if [ ! -f "$AUTHENTIK_NETWORK_POLICY_FILE" ]; then
  fail "Authentik NetworkPolicy does not exist at $AUTHENTIK_NETWORK_POLICY_FILE"
fi

# Both kube-system namespace and port 9000 must be present in the ingress section
if ! awk '
  BEGIN { in_ingress=0; found_kube_system=0; found_9000=0 }
  /^[[:space:]]*ingress:/ { in_ingress=1 }
  /^[[:space:]]*egress:/  { in_ingress=0 }
  in_ingress && /kubernetes\.io\/metadata\.name:[[:space:]]*kube-system/ { found_kube_system=1 }
  in_ingress && /port:[[:space:]]*9000/ { found_9000=1 }
  END { exit !(found_kube_system && found_9000) }
' "$AUTHENTIK_NETWORK_POLICY_FILE"; then
  fail "Authentik NetworkPolicy must allow ingress from kube-system namespace (Traefik) on port 9000. WordPress OIDC token exchange now routes through Traefik HTTPS. Without this ingress rule, Traefik cannot proxy token exchange requests to Authentik."
fi

echo "        - Authentik NetworkPolicy ingress rule for kube-system (Traefik) on port 9000 is present"

echo "    - WordPress network policy egress for OIDC token exchange is valid"
