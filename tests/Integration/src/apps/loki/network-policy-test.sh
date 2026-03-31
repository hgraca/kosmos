#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "LOKI NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating loki network policy"

NETWORK_POLICY="src/apps/loki/k8s/network-policy.yaml"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "Loki network policy manifest not found: $NETWORK_POLICY"
fi

# ============================================================================
# Test 1: Default deny policy exists with both Ingress + Egress policyTypes,
#         targeting loki pods via app.kubernetes.io/name: loki
# ============================================================================
echo "      - checking default deny policy exists for loki pods"
if ! grep -Eq 'name:[[:space:]]*loki-default-deny([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing default deny policy metadata.name: loki-default-deny"
fi

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*loki([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must target loki pods via app.kubernetes.io/name: loki"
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
# Test 2: Ingress allow rule from vector pods on port 3100
# ============================================================================
echo "      - checking ingress allow rule from vector pods on port 3100"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*vector([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from app.kubernetes.io/name: vector pods — Vector pushes logs to Loki"
fi

echo "      - checking ingress port 3100 is allowed for vector"
if ! grep -Eq 'port:[[:space:]]*3100([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow port 3100 — Loki's HTTP API port for log ingestion and querying"
fi

# ============================================================================
# Test 3: Ingress allow rule from grafana pods on port 3100
# ============================================================================
echo "      - checking ingress allow rule from grafana pods on port 3100"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*grafana([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from app.kubernetes.io/name: grafana pods — future Grafana query integration"
fi

# Verify port 3100 appears at least twice (once for vector ingress, once for grafana ingress)
port_3100_count=$(grep -Ec 'port:[[:space:]]*3100([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$port_3100_count" -lt 2 ]; then
  fail "NetworkPolicy must allow port 3100 for both vector and grafana ingress (found only $port_3100_count occurrence(s))"
fi

# ============================================================================
# Test 4: Egress for DNS port 53 (UDP + TCP) to CoreDNS in kube-system
# ============================================================================
echo "      - checking DNS egress rule (port 53) is present"
if ! grep -Eq 'port:[[:space:]]*53([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow DNS egress on port 53 — Loki needs hostname resolution"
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
# Test 5: Pod selector in allow policy also matches app.kubernetes.io/name: loki
#         The label must appear at least twice (once in default-deny, once in allow policy)
# ============================================================================
echo "      - checking allow policy pod selector matches app.kubernetes.io/name: loki"
match_count=$(grep -Ec 'app\.kubernetes\.io/name:[[:space:]]*loki([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$match_count" -lt 2 ]; then
  fail "Both NetworkPolicy resources must target pods via app.kubernetes.io/name: loki (found only $match_count occurrence(s))"
fi

echo "    - loki network policy is valid"
