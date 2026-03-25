#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik network policy runtime dependencies"

AUTHENTIK_NETWORK_POLICY="src/apps/authentik/k8s/network-policy.yaml"

if [ ! -f "$AUTHENTIK_NETWORK_POLICY" ]; then
  fail "Missing Authentik network policy manifest: $AUTHENTIK_NETWORK_POLICY"
fi

echo "      - checking deny-by-default policy exists for authentik pods"
if ! grep -Eq 'name:[[:space:]]*authentik-default-deny([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "Missing default deny policy metadata.name: authentik-default-deny"
fi

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*authentik([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "NetworkPolicy must target authentik pods via app.kubernetes.io/name label"
fi

if ! grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "NetworkPolicy is missing Ingress policy type"
fi

if ! grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "NetworkPolicy is missing Egress policy type"
fi

echo "      - checking explicit traefik ingress allowance"
if ! grep -Eq 'name:[[:space:]]*authentik-allow-http-from-app-net([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "Missing ingress allow policy for Authentik traffic"
fi

if ! grep -Eq 'kubernetes\.io/metadata\.name:[[:space:]]*kube-system([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "Ingress allow policy must scope source namespace to kube-system (Traefik)"
fi

if ! grep -Eq 'port:[[:space:]]*9000([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "Ingress allow policy must allow Authentik runtime port 9000"
fi

echo "      - checking backend egress allowance remains scoped"
if ! grep -Eq '^[[:space:]]*egress:[[:space:]]*$' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "NetworkPolicy must define explicit egress rules for runtime dependencies"
fi

if ! grep -Eq 'port:[[:space:]]*5432([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "NetworkPolicy must allow PostgreSQL egress on TCP 5432"
fi

if ! grep -Eq 'port:[[:space:]]*6379([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "NetworkPolicy must allow Redis egress on TCP 6379"
fi

if grep -Eq 'cidr:[[:space:]]*(0\.0\.0\.0/0|::/0)([[:space:]]|$)' "$AUTHENTIK_NETWORK_POLICY"; then
  fail "NetworkPolicy must not allow unrestricted egress via 0.0.0.0/0 or ::/0"
fi

echo "    - authentik network policy runtime dependencies are valid"
