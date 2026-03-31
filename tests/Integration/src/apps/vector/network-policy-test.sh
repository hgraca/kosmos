#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VECTOR NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating vector network policy"

NETWORK_POLICY="src/apps/vector/k8s/network-policy.yaml"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "Vector network policy manifest not found: $NETWORK_POLICY"
fi

# ============================================================================
# Test 1: Default deny policy exists with both Ingress + Egress policyTypes,
#         targeting vector pods via app.kubernetes.io/name: vector
# ============================================================================
echo "      - checking default deny policy exists for vector pods"
if ! grep -Eq 'name:[[:space:]]*vector-default-deny([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing default deny policy metadata.name: vector-default-deny"
fi

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*vector([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must target vector pods via app.kubernetes.io/name: vector"
fi

echo "      - checking default deny policy includes Ingress policyType"
if ! grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Default deny NetworkPolicy is missing Ingress policyType — both Ingress and Egress must be denied"
fi

echo "      - checking default deny policy includes Egress policyType"
if ! grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Default deny NetworkPolicy is missing Egress policyType — both Ingress and Egress must be denied"
fi

# ============================================================================
# Test 2: Egress allow rule for Kubernetes API server port 6443 exists
# ============================================================================
echo "      - checking egress rule for Kubernetes API server (port 6443) exists"
if ! grep -Eq 'port:[[:space:]]*6443([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow egress to port 6443 (Kubernetes API server) — Vector uses it for pod metadata enrichment via list+watch"
fi

if ! grep -Eq 'name:[[:space:]]*vector-allow-kube-api-egress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing egress allow policy metadata.name: vector-allow-kube-api-egress"
fi

# ============================================================================
# Test 3: Egress allow rule for DNS port 53 (UDP + TCP) to kube-system exists
# ============================================================================
echo "      - checking DNS egress rule (port 53) is present"
if ! grep -Eq 'port:[[:space:]]*53([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow DNS egress on port 53 — Vector needs hostname resolution"
fi

echo "      - checking DNS egress rule allows UDP protocol"
if ! grep -Eq 'protocol:[[:space:]]*UDP([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy DNS egress must include UDP protocol (DNS uses UDP by default)"
fi

echo "      - checking DNS egress rule allows TCP protocol"
if ! grep -Eq 'protocol:[[:space:]]*TCP([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy DNS egress must include TCP protocol (DNS uses TCP for large responses)"
fi

echo "      - checking DNS egress rule targets kube-system namespace (CoreDNS)"
if ! grep -Eq 'kubernetes\.io/metadata\.name:[[:space:]]*kube-system([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy DNS egress must be scoped to kube-system namespace (CoreDNS pods)"
fi

# ============================================================================
# Test 4: No ingress allow rules exist
#         Vector has no inbound connections — the default deny covers ingress.
#         The egress allow policy must NOT contain an ingress: section.
# ============================================================================
echo "      - checking no ingress allow rules exist (Vector has no inbound connections)"
if ! awk '
  BEGIN { in_allow_policy=0; found_ingress_allow=0 }
  # Track entry into the allow policy (the one after the default deny separator)
  /name:[[:space:]]*vector-allow-kube-api-egress/ { in_allow_policy=1 }
  # Within the allow policy, an ingress: key would be an ingress allow rule
  in_allow_policy && /^[[:space:]]*ingress:[[:space:]]*$/ { found_ingress_allow=1 }
  END { exit found_ingress_allow }
' "$NETWORK_POLICY"; then
  fail "NetworkPolicy vector-allow-kube-api-egress must NOT contain an ingress: section — Vector has no inbound connections"
fi

# ============================================================================
# Test 5: Pod selector in allow policy also matches app.kubernetes.io/name: vector
# ============================================================================
echo "      - checking allow policy pod selector matches app.kubernetes.io/name: vector"
# The label must appear at least twice (once in default-deny, once in allow policy)
match_count=$(grep -Ec 'app\.kubernetes\.io/name:[[:space:]]*vector([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$match_count" -lt 2 ]; then
  fail "Both NetworkPolicy resources must target pods via app.kubernetes.io/name: vector (found only $match_count occurrence(s))"
fi

echo "    - vector network policy is valid"
