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
# Test 1: The OIDC token exchange egress rule targets the Authentik pod
#         directly in the kosmos namespace on port 9000 (post-DNAT container port).
#
# Rationale (cluster-dns-resolution epic, Task 4):
#   WordPress backend server-to-server OIDC calls (token, userinfo) use
#   internal Kubernetes service DNS: http://authentik (kosmos namespace).
#   This bypasses Traefik and the mkcert TLS trust problem entirely.
#
#   WHY port 9000 and not port 80:
#   K3s kube-router evaluates NetworkPolicy egress port matching on the
#   **post-DNAT destination port**, not the Kubernetes Service port.
#   The Authentik Service maps port 80 → targetPort 9000 (the container's
#   actual listening port). After DNAT, the packet's destination port is 9000,
#   so the egress rule must allow port 9000 — allowing port 80 is silently
#   ignored by kube-router.
#
#   The OIDC token exchange (POST /application/o/token/) goes:
#     WordPress pod → Authentik Service (kosmos:80) --DNAT--> Authentik pod (:9000)
#
#   Browser-facing calls (authorize, logout) still go through
#   https://authentik.kosmos.local (Traefik), but those are handled by the
#   user's browser — not by WordPress server-side code.
# ============================================================================
echo "      - checking egress rule targets Authentik pod (kosmos namespace) on port 9000 (post-DNAT) for OIDC token exchange"

# The policy must allow egress to the Authentik pod on port 9000 (post-DNAT container port).
# The Authentik Service maps 80 → 9000; kube-router matches on post-DNAT port 9000.
if ! awk '
  BEGIN { in_egress=0; found_authentik=0; found_9000=0 }
  /^[[:space:]]*egress:/ { in_egress=1 }
  in_egress && /app\.kubernetes\.io\/name:[[:space:]]*authentik/ { found_authentik=1 }
  in_egress && /port:[[:space:]]*9000/ { found_9000=1 }
  END { exit !(found_authentik && found_9000) }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy must have an egress rule targeting app.kubernetes.io/name: authentik on port 9000 (post-DNAT). The OIDC token exchange (POST /application/o/token/) goes directly to the Authentik pod in the kosmos namespace. The Authentik Service maps port 80 → targetPort 9000; k3s kube-router evaluates egress on the post-DNAT port (9000), so port 80 is silently ignored."
fi

echo "        - egress rule for Authentik pod on port 9000 (post-DNAT container port) is present"

# ============================================================================
# Test 2: The egress rule for OIDC must NOT target kube-system:8443.
#         The Traefik HTTPS path is no longer needed for backend OIDC calls —
#         WordPress uses http://authentik (internal DNS) for token/userinfo.
# ============================================================================
echo "      - checking that egress rule does NOT target kube-system on port 8443 (old HTTPS path no longer needed)"

# The kube-system:8443 rule was required when OIDC token exchange went through
# Traefik. Now that backend calls use internal HTTP directly to Authentik,
# this rule is obsolete and must be removed.
if awk '
  BEGIN {
    in_egress          = 0
    in_rule            = 0
    saw_kube_system    = 0
    saw_8443           = 0
    found_bad_rule     = 0
  }

  # Enter the top-level egress section
  /^[[:space:]]*egress:/ { in_egress = 1; next }

  in_egress {
    # A new rule starts with "- to:" at the first list level
    if ($0 ~ /^[[:space:]]*-[[:space:]]*to:/) {
      # If we just finished a previous rule, check if it was bad
      if (in_rule && saw_kube_system && saw_8443) {
        found_bad_rule = 1
      }
      # Reset for new rule
      in_rule          = 1
      saw_kube_system  = 0
      saw_8443         = 0
      next
    }

    if (in_rule) {
      if ($0 ~ /kubernetes\.io\/metadata\.name:[[:space:]]*kube-system/) {
        saw_kube_system = 1
      }
      if ($0 ~ /port:[[:space:]]*8443/) {
        saw_8443 = 1
      }
    }
  }

  END {
    # Check the last rule
    if (in_rule && saw_kube_system && saw_8443) {
      found_bad_rule = 1
    }
    exit !found_bad_rule
  }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy still has an egress rule targeting kube-system on port 8443. This rule was required for OIDC token exchange via Traefik HTTPS, but has been superseded: backend OIDC calls now use http://authentik (container port 9000 via Service port 80, kosmos namespace) directly. Remove the kube-system:8443 egress rule."
fi

echo "        - no egress rule targeting kube-system on port 8443 (old HTTPS path correctly removed)"

# ============================================================================
# Test 3: The Authentik egress rule targets pods in the kosmos namespace
#         using the app.kubernetes.io/name: authentik pod selector.
#         A namespaceSelector scoping it to kosmos is optional (same namespace
#         means the NetworkPolicy applies within kosmos by default), but the
#         podSelector label must be correct.
# ============================================================================
echo "      - checking that Authentik egress uses the correct pod label selector"

if ! grep -q "app\.kubernetes\.io/name:[[:space:]]*authentik" <<< "$np_content"; then
  fail "WordPress network policy egress rule for OIDC must use podSelector app.kubernetes.io/name: authentik to target the Authentik pod directly in the kosmos namespace"
fi

echo "        - Authentik pod label selector is correct (app.kubernetes.io/name: authentik)"

# ============================================================================
# Test 4: Authentik NetworkPolicy permits WordPress ingress on port 9000.
#
# Rationale (cluster-dns-resolution epic, Task 3):
#   WordPress pods send backend OIDC calls directly to http://authentik
#   (Service port 80 → DNAT → container port 9000). Authentik has a
#   deny-by-default NetworkPolicy, so it must explicitly allow ingress from
#   WordPress pods in the kosmos namespace on port 9000. This test guards
#   against regression — if the WordPress ingress rule is removed from the
#   Authentik policy, OIDC token exchange will silently fail at runtime.
# ============================================================================
echo "      - checking Authentik NetworkPolicy allows ingress from WordPress pods on port 9000"

AUTHENTIK_NETWORK_POLICY_FILE="src/apps/authentik/k8s/network-policy.yaml"

if [ ! -f "$AUTHENTIK_NETWORK_POLICY_FILE" ]; then
  fail "Authentik NetworkPolicy does not exist at $AUTHENTIK_NETWORK_POLICY_FILE"
fi

# Both the pod label selector and port 9000 must be present in the ingress section
if ! awk '
  BEGIN { in_ingress=0; found_wordpress=0; found_9000=0 }
  /^[[:space:]]*ingress:/ { in_ingress=1 }
  /^[[:space:]]*egress:/  { in_ingress=0 }
  in_ingress && /app\.kubernetes\.io\/name:[[:space:]]*wordpress/ { found_wordpress=1 }
  in_ingress && /port:[[:space:]]*9000/ { found_9000=1 }
  END { exit !(found_wordpress && found_9000) }
' "$AUTHENTIK_NETWORK_POLICY_FILE"; then
  fail "Authentik NetworkPolicy must allow ingress from app.kubernetes.io/name: wordpress pods on port 9000. WordPress backend OIDC calls (token, userinfo) go directly to http://authentik (Service:80 → container:9000) inside the kosmos namespace, bypassing Traefik. Without this ingress rule, WordPress OIDC token exchange is silently blocked."
fi

echo "        - Authentik NetworkPolicy ingress rule for WordPress pods on port 9000 is present"

echo "    - WordPress network policy egress for OIDC token exchange is valid"
