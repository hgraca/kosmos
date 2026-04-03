#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE-WEBUI NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage-webui network policy"

NETWORK_POLICY="src/apps/garage-webui/k8s/network-policy.yaml"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "Garage-webui network policy manifest not found: $NETWORK_POLICY"
fi

# ============================================================================
# Test 1: Default deny policy exists with both Ingress + Egress policyTypes,
#         targeting garage-webui pods via app.kubernetes.io/name: garage-webui
# ============================================================================
echo "      - checking default deny policy exists for garage-webui pods"
if ! grep -Eq 'name:[[:space:]]*garage-webui-default-deny([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing default deny policy metadata.name: garage-webui-default-deny"
fi

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*garage-webui([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must target garage-webui pods via app.kubernetes.io/name: garage-webui"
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
# Test 2: Ingress allow rule from kube-system namespace (Traefik) on port 3909
# ============================================================================
echo "      - checking ingress allow rule from kube-system on port 3909"
if ! grep -Eq 'kubernetes\.io/metadata\.name:[[:space:]]*kube-system([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from kube-system namespace — Traefik routes external traffic to Garage Web UI"
fi

echo "      - checking ingress port 3909 is allowed from Traefik"
if ! grep -Eq 'port:[[:space:]]*3909([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow port 3909 — Garage Web UI's HTTP port for Traefik ingress routing"
fi

# ============================================================================
# Test 3: Egress to garage pods on port 3900 (S3 API)
# ============================================================================
echo "      - checking egress allow rule to garage pods on port 3900 (S3 API)"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*garage([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow egress to app.kubernetes.io/name: garage pods — Garage Web UI uses Garage's S3 and admin APIs"
fi

echo "      - checking egress port 3900 is allowed (Garage S3 API)"
if ! grep -Eq 'port:[[:space:]]*3900([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow egress to port 3900 — Garage's S3-compatible API port"
fi

# ============================================================================
# Test 4: Egress to garage pods on port 3903 (admin API)
# ============================================================================
echo "      - checking egress port 3903 is allowed (Garage admin API)"
if ! grep -Eq 'port:[[:space:]]*3903([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow egress to port 3903 — Garage's admin API port for bucket and key management"
fi

# ============================================================================
# Test 5: Egress for DNS port 53 (UDP + TCP) to CoreDNS in kube-system
# ============================================================================
echo "      - checking DNS egress rule (port 53) is present"
if ! grep -Eq 'port:[[:space:]]*53([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow DNS egress on port 53 — Garage Web UI needs hostname resolution for Garage service DNS"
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
# Test 6: Pod selector in all policies matches app.kubernetes.io/name: garage-webui
#         With at least 3 NetworkPolicy resources (default-deny, allow-ingress, allow-egress)
#         the label must appear at least 3 times.
# ============================================================================
echo "      - checking all policy pod selectors match app.kubernetes.io/name: garage-webui"
match_count=$(grep -Ec 'app\.kubernetes\.io/name:[[:space:]]*garage-webui([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$match_count" -lt 3 ]; then
  fail "All 3 NetworkPolicy resources must target pods via app.kubernetes.io/name: garage-webui (found only $match_count occurrence(s))"
fi

# ============================================================================
# Test 7: At least 3 NetworkPolicy resources (default-deny + allow-ingress + allow-egress)
# ============================================================================
echo "      - checking at least 3 NetworkPolicy resources exist"
np_count=$(grep -Ec 'kind:[[:space:]]*NetworkPolicy([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$np_count" -lt 3 ]; then
  fail "garage-webui network-policy.yaml must define at least 3 NetworkPolicy resources: default-deny, allow-ingress, allow-egress (found only $np_count)"
fi

echo "    - garage-webui network policy is valid"
