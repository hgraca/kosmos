#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GRAFANA NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating grafana network policy"

NETWORK_POLICY="src/apps/grafana/k8s/network-policy.yaml"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "Grafana network policy manifest not found: $NETWORK_POLICY"
fi

# ============================================================================
# Test 1: Default deny policy exists with both Ingress + Egress policyTypes,
#         targeting grafana pods via app.kubernetes.io/name: grafana
# ============================================================================
echo "      - checking default deny policy exists for grafana pods"
if ! grep -Eq 'name:[[:space:]]*grafana-default-deny([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing default deny policy metadata.name: grafana-default-deny"
fi

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*grafana([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must target grafana pods via app.kubernetes.io/name: grafana"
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
# Test 2: Ingress allow rule from kube-system namespace (Traefik) on port 3000
# ============================================================================
echo "      - checking ingress allow rule from kube-system on port 3000"
if ! grep -Eq 'name:[[:space:]]*grafana-allow-ingress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing ingress allow policy metadata.name: grafana-allow-ingress"
fi

if ! grep -Eq 'kubernetes\.io/metadata\.name:[[:space:]]*kube-system([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from kube-system namespace — Traefik routes external traffic to Grafana"
fi

echo "      - checking ingress port 3000 is allowed from Traefik"
if ! grep -Eq 'port:[[:space:]]*3000([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow port 3000 — Grafana's HTTP API port for Traefik ingress routing"
fi

# ============================================================================
# Test 3: Egress allow rule to Loki pods on port 3100
# ============================================================================
echo "      - checking egress allow rule to loki pods on port 3100"
if ! grep -Eq 'name:[[:space:]]*grafana-allow-egress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing egress allow policy metadata.name: grafana-allow-egress"
fi

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*loki([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow egress to app.kubernetes.io/name: loki pods — Grafana queries Loki for log data"
fi

echo "      - checking loki egress rule allows port 3100"
if ! grep -Eq 'port:[[:space:]]*3100([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow egress to port 3100 — Loki's HTTP API port for log querying"
fi

# ============================================================================
# Test 4: Egress for DNS port 53 (UDP + TCP) to CoreDNS in kube-system
# ============================================================================
echo "      - checking DNS egress rule (port 53) is present"
if ! grep -Eq 'port:[[:space:]]*53([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow DNS egress on port 53 — Grafana needs hostname resolution for Loki service DNS"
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
# kube-system must appear at least twice: once for Traefik ingress source, once for CoreDNS egress target
kube_system_count=$(grep -Ec 'kubernetes\.io/metadata\.name:[[:space:]]*kube-system([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$kube_system_count" -lt 2 ]; then
  fail "NetworkPolicy must reference kube-system namespace at least twice — once for Traefik ingress, once for CoreDNS egress (found only $kube_system_count occurrence(s))"
fi

# ============================================================================
# Test 5: Pod selector in all policies matches app.kubernetes.io/name: grafana
#         With at least 3 NetworkPolicy resources (default-deny, allow-ingress, allow-egress)
#         the label must appear at least 3 times.
# ============================================================================
echo "      - checking all policy pod selectors match app.kubernetes.io/name: grafana"
match_count=$(grep -Ec 'app\.kubernetes\.io/name:[[:space:]]*grafana([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$match_count" -lt 3 ]; then
  fail "All 3 NetworkPolicy resources must target pods via app.kubernetes.io/name: grafana (found only $match_count occurrence(s))"
fi

# ============================================================================
# Test 6: At least 3 NetworkPolicy resources (default-deny + ingress + egress)
# ============================================================================
echo "      - checking at least 3 NetworkPolicy resources exist"
np_count=$(grep -Ec 'kind:[[:space:]]*NetworkPolicy([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$np_count" -lt 3 ]; then
  fail "grafana network-policy.yaml must define at least 3 NetworkPolicy resources: default-deny, allow-ingress, allow-egress (found only $np_count)"
fi

echo "    - grafana network policy is valid"
