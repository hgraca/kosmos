#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VALKEY NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating valkey network policy"

NETWORK_POLICY="src/apps/valkey/k8s/network-policy.yaml"

# ─── Test 1: network-policy.yaml exists ─────────────────────────────────────

echo "      - checking network-policy.yaml exists"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "Valkey network policy manifest not found: $NETWORK_POLICY"
fi

# ─── Test 2: file contains NetworkPolicy kind ────────────────────────────────

echo "      - checking file contains kind: NetworkPolicy"

if ! grep -Eq 'kind:[[:space:]]*NetworkPolicy([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy manifest does not contain 'kind: NetworkPolicy'"
fi

# ─── Test 3: default deny with both Ingress and Egress policyTypes ───────────

echo "      - checking default deny policy exists for valkey pods"

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*valkey([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must target valkey pods via app.kubernetes.io/name: valkey"
fi

echo "      - checking default deny policy includes Ingress policyType"

if ! grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Default deny NetworkPolicy is missing Ingress policyType — both Ingress and Egress must be denied by default"
fi

echo "      - checking default deny policy includes Egress policyType"

if ! grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Default deny NetworkPolicy is missing Egress policyType — both Ingress and Egress must be denied by default"
fi

echo "    - valkey network-policy.yaml configuration is valid"
