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
#         on port 443 — NOT the Authentik pod directly.
#
# Rationale (ARCH-2026-03-28-001 §A + backlog Task 1):
#   WordPress resolves https://authentik.kosmos.local through the host DNS which
#   points to the Traefik LoadBalancer in the kube-system namespace. The token
#   exchange call (POST /application/o/token/) goes:
#     WordPress pod → Traefik (kube-system:443) → Authentik Service (port 80)
#
#   The Authentik pod listens on port 9000 (container) / 80 (service). Targeting
#   app.kubernetes.io/name: authentik on port 443 matches nothing — Authentik does
#   not listen on 443 — and silently blocks the OIDC token exchange.
# ============================================================================
echo "      - checking egress rule targets Traefik (kube-system) on port 443 for OIDC token exchange"

# The policy must allow egress to the kube-system namespace on port 443
# (Traefik terminates TLS; the OIDC token exchange goes through it)

# Find the section that allows port 443 egress
if ! grep -q "443" <<< "$np_content"; then
  fail "WordPress network policy must allow egress on port 443 for OIDC token exchange (https://authentik.kosmos.local)"
fi

# Verify the port 443 egress rule targets kube-system namespace (Traefik), not Authentik pod
# We check that kube-system is mentioned in the vicinity of port 443

# Extract the egress rules block containing port 443
# Strategy: check that kubernetes.io/metadata.name: kube-system appears in the policy,
# associated with port 443, meaning the OIDC token exchange goes through Traefik
if ! awk '
  BEGIN { in_egress=0; found_kube_system=0; found_443=0 }
  /^[[:space:]]*egress:/ { in_egress=1 }
  in_egress && /kubernetes\.io\/metadata\.name:[[:space:]]*kube-system/ { found_kube_system=1 }
  in_egress && /port:[[:space:]]*443/ { found_443=1 }
  END { exit !(found_kube_system && found_443) }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy must have an egress rule targeting namespace kube-system on port 443. The OIDC token exchange (POST /application/o/token/) goes through Traefik in kube-system — not directly to the Authentik pod. See ARCH-2026-03-28-001 §A."
fi

echo "        - egress rule for kube-system on port 443 is present"

# ============================================================================
# Test 2: The egress rule for OIDC must NOT target app.kubernetes.io/name: authentik
#         on port 443 — Authentik does not listen on port 443.
#
# The Authentik pod listens on port 9000 (container) / 80 (service).
# A rule targeting authentik:443 matches nothing and silently blocks OIDC.
# ============================================================================
echo "      - checking that egress rule does NOT target authentik pod on port 443 (wrong port)"

# Use awk to detect if there is an egress rule where BOTH:
#   (a) app.kubernetes.io/name: authentik is the podSelector target, AND
#   (b) port 443 is specified in the same rule block
#
# We walk the YAML egress rules: each rule starts with a "- to:" block.
# Within a rule block, if we see the authentik label AND port 443, that's wrong.
if awk '
  BEGIN {
    in_egress        = 0
    in_rule          = 0
    saw_authentik    = 0
    saw_443          = 0
    found_bad_rule   = 0
    rule_depth       = 0
  }

  # Enter the top-level egress section
  /^[[:space:]]*egress:/ { in_egress = 1; next }

  in_egress {
    # A new rule starts with "- to:" at the first list level
    if ($0 ~ /^[[:space:]]*-[[:space:]]*to:/) {
      # If we just finished a previous rule, check if it was bad
      if (in_rule && saw_authentik && saw_443) {
        found_bad_rule = 1
      }
      # Reset for new rule
      in_rule       = 1
      saw_authentik = 0
      saw_443       = 0
      next
    }

    # Also handle "- to:" spread as separate "to:" after a "- " opener
    if (in_rule) {
      if ($0 ~ /app\.kubernetes\.io\/name:[[:space:]]*authentik/) {
        saw_authentik = 1
      }
      if ($0 ~ /port:[[:space:]]*443/) {
        saw_443 = 1
      }
    }
  }

  END {
    # Check the last rule
    if (in_rule && saw_authentik && saw_443) {
      found_bad_rule = 1
    }
    exit !found_bad_rule
  }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy has an egress rule targeting app.kubernetes.io/name: authentik on port 443. This is WRONG — Authentik does not listen on port 443 (it listens on port 9000/container, 80/service). The OIDC token exchange goes through Traefik in kube-system on port 443. Replace the authentik:443 rule with a kube-system:443 rule. See ARCH-2026-03-28-001 §A and backlog Task 1."
fi

echo "        - no egress rule targeting authentik pod on port 443 (correct)"

# ============================================================================
# Test 3: Verify the OIDC token exchange path is fully covered:
#         The kube-system:443 egress rule must have a namespaceSelector that
#         explicitly targets the kube-system namespace (not just any namespace).
# ============================================================================
echo "      - checking that kube-system:443 egress uses explicit namespaceSelector"

if ! grep -q "kubernetes.io/metadata.name.*kube-system\|kube-system.*kubernetes.io/metadata.name" <<< "$np_content"; then
  fail "WordPress network policy egress rule for port 443 must use an explicit namespaceSelector with kubernetes.io/metadata.name: kube-system to scope the rule to Traefik"
fi

echo "        - kube-system namespaceSelector is explicit"

echo "    - WordPress network policy egress for OIDC token exchange is valid"
