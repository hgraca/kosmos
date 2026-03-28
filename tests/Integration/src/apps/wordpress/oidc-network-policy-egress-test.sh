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
#         on port 8443 — NOT port 443 (the Service port), and NOT the Authentik
#         pod directly.
#
# Rationale (ARCH-2026-03-28-001 §A + backlog Task 2):
#   WordPress resolves https://authentik.kosmos.local through the host DNS which
#   points to the Traefik LoadBalancer in the kube-system namespace. The token
#   exchange call (POST /application/o/token/) goes:
#     WordPress pod → Traefik (kube-system:8443) → Authentik Service (port 80)
#
#   WHY port 8443 and not 443:
#   kube-router (k3s's network policy controller) evaluates egress port matching
#   on the POST-DNAT destination port — i.e., the actual port the target container
#   is listening on, AFTER kube-proxy has translated the Service port. The Traefik
#   Service maps port 443 → targetPort 8443 (websecure). So kube-router sees the
#   connection going to port 8443, not port 443, and the rule must reflect that.
#   Using port 443 in the NetworkPolicy looks correct but is silently ignored by
#   kube-router, blocking the OIDC token exchange.
#
#   The Authentik pod listens on port 9000 (container) / 80 (service). Targeting
#   app.kubernetes.io/name: authentik on port 8443 matches nothing — Authentik
#   does not listen on 8443 — and silently blocks the OIDC token exchange.
# ============================================================================
echo "      - checking egress rule targets Traefik (kube-system) on port 8443 for OIDC token exchange"

# The policy must allow egress to the kube-system namespace on port 8443
# (Traefik terminates TLS; the OIDC token exchange goes through it.
#  Port 8443 is Traefik's actual HTTPS listening port — the post-DNAT port
#  that kube-router evaluates for NetworkPolicy matching.)

# Find the section that allows port 8443 egress
if ! grep -q "8443" <<< "$np_content"; then
  fail "WordPress network policy must allow egress on port 8443 for OIDC token exchange (https://authentik.kosmos.local). Port 8443 is the post-DNAT port kube-router evaluates (Traefik Service maps 443 → targetPort 8443)."
fi

# Verify the port 8443 egress rule targets kube-system namespace (Traefik), not Authentik pod
# We check that kube-system is mentioned in the vicinity of port 8443

# Extract the egress rules block containing port 8443
# Strategy: check that kubernetes.io/metadata.name: kube-system appears in the policy,
# associated with port 8443, meaning the OIDC token exchange goes through Traefik
if ! awk '
  BEGIN { in_egress=0; found_kube_system=0; found_8443=0 }
  /^[[:space:]]*egress:/ { in_egress=1 }
  in_egress && /kubernetes\.io\/metadata\.name:[[:space:]]*kube-system/ { found_kube_system=1 }
  in_egress && /port:[[:space:]]*8443/ { found_8443=1 }
  END { exit !(found_kube_system && found_8443) }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy must have an egress rule targeting namespace kube-system on port 8443. The OIDC token exchange (POST /application/o/token/) goes through Traefik in kube-system — not directly to the Authentik pod. Port 8443 is the post-DNAT port kube-router evaluates (Traefik Service maps 443 → targetPort 8443). See ARCH-2026-03-28-001 §A."
fi

echo "        - egress rule for kube-system on port 8443 is present"

# ============================================================================
# Test 2: The egress rule for OIDC must NOT target app.kubernetes.io/name: authentik
#         on port 8443 — Authentik does not listen on port 8443.
#
# The Authentik pod listens on port 9000 (container) / 80 (service).
# A rule targeting authentik:8443 matches nothing and silently blocks OIDC.
# ============================================================================
echo "      - checking that egress rule does NOT target authentik pod on port 8443 (wrong port)"

# Use awk to detect if there is an egress rule where BOTH:
#   (a) app.kubernetes.io/name: authentik is the podSelector target, AND
#   (b) port 8443 is specified in the same rule block
#
# We walk the YAML egress rules: each rule starts with a "- to:" block.
# Within a rule block, if we see the authentik label AND port 8443, that's wrong.
if awk '
  BEGIN {
    in_egress        = 0
    in_rule          = 0
    saw_authentik    = 0
    saw_8443         = 0
    found_bad_rule   = 0
    rule_depth       = 0
  }

  # Enter the top-level egress section
  /^[[:space:]]*egress:/ { in_egress = 1; next }

  in_egress {
    # A new rule starts with "- to:" at the first list level
    if ($0 ~ /^[[:space:]]*-[[:space:]]*to:/) {
      # If we just finished a previous rule, check if it was bad
      if (in_rule && saw_authentik && saw_8443) {
        found_bad_rule = 1
      }
      # Reset for new rule
      in_rule       = 1
      saw_authentik = 0
      saw_8443      = 0
      next
    }

    # Also handle "- to:" spread as separate "to:" after a "- " opener
    if (in_rule) {
      if ($0 ~ /app\.kubernetes\.io\/name:[[:space:]]*authentik/) {
        saw_authentik = 1
      }
      if ($0 ~ /port:[[:space:]]*8443/) {
        saw_8443 = 1
      }
    }
  }

  END {
    # Check the last rule
    if (in_rule && saw_authentik && saw_8443) {
      found_bad_rule = 1
    }
    exit !found_bad_rule
  }
' "$NETWORK_POLICY_FILE"; then
  fail "WordPress network policy has an egress rule targeting app.kubernetes.io/name: authentik on port 8443. This is WRONG — Authentik does not listen on port 8443 (it listens on port 9000/container, 80/service). The OIDC token exchange goes through Traefik in kube-system on port 8443 (post-DNAT). Replace the authentik:8443 rule with a kube-system:8443 rule. See ARCH-2026-03-28-001 §A and backlog Task 2."
fi

echo "        - no egress rule targeting authentik pod on port 8443 (correct)"

# ============================================================================
# Test 3: Verify the OIDC token exchange path is fully covered:
#         The kube-system:8443 egress rule must have a namespaceSelector that
#         explicitly targets the kube-system namespace (not just any namespace).
# ============================================================================
echo "      - checking that kube-system:8443 egress uses explicit namespaceSelector"

if ! grep -q "kubernetes.io/metadata.name.*kube-system\|kube-system.*kubernetes.io/metadata.name" <<< "$np_content"; then
  fail "WordPress network policy egress rule for port 8443 must use an explicit namespaceSelector with kubernetes.io/metadata.name: kube-system to scope the rule to Traefik"
fi

echo "        - kube-system namespaceSelector is explicit"

echo "    - WordPress network policy egress for OIDC token exchange is valid"
