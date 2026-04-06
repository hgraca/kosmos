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

# ─── Test 4: Authentik ingress allow rule ────────────────────────────────────

echo "      - checking ingress allow rule from authentik pods"

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*authentik([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from app.kubernetes.io/name: authentik pods — Authentik uses Valkey for session storage"
fi

# ─── Test 5: WordPress ingress allow rule ────────────────────────────────────

echo "      - checking ingress allow rule from wordpress pods"

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*wordpress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from app.kubernetes.io/name: wordpress pods — WordPress uses Valkey for object caching"
fi

# ─── Test 6: port 6379 allowed ───────────────────────────────────────────────

echo "      - checking port 6379 is allowed (Valkey/Redis protocol)"

if ! grep -Eq 'port:[[:space:]]*6379([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow port 6379 — Valkey/Redis protocol port for cache and session connections"
fi

echo "    - valkey network-policy.yaml configuration is valid"
