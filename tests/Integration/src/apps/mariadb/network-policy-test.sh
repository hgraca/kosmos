#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MARIADB NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mariadb network policy"

NETWORK_POLICY="src/apps/mariadb/k8s/network-policy.yaml"

# ─── Test 1: network-policy.yaml exists ─────────────────────────────────────

echo "      - checking network-policy.yaml exists"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "MariaDB network policy manifest not found: $NETWORK_POLICY"
fi

# ─── Test 2: file contains NetworkPolicy kind ────────────────────────────────

echo "      - checking file contains kind: NetworkPolicy"

if ! grep -Eq 'kind:[[:space:]]*NetworkPolicy([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy manifest does not contain 'kind: NetworkPolicy'"
fi

# ─── Test 3: default deny with both Ingress and Egress policyTypes ───────────

echo "      - checking default deny policy exists for mariadb pods"

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*mariadb([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must target mariadb pods via app.kubernetes.io/name: mariadb"
fi

echo "      - checking default deny policy includes Ingress policyType"

if ! grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Default deny NetworkPolicy is missing Ingress policyType — both Ingress and Egress must be denied by default"
fi

echo "      - checking default deny policy includes Egress policyType"

if ! grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Default deny NetworkPolicy is missing Egress policyType — both Ingress and Egress must be denied by default"
fi

# ─── Test 4: WordPress ingress allow rule ────────────────────────────────────

echo "      - checking ingress allow rule from wordpress pods"

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*wordpress([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from app.kubernetes.io/name: wordpress pods — WordPress is the only MariaDB client"
fi

# ─── Test 5: port 3306 allowed ───────────────────────────────────────────────

echo "      - checking port 3306 is allowed (MySQL protocol)"

if ! grep -Eq 'port:[[:space:]]*3306([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow port 3306 — MySQL/MariaDB protocol port for database connections"
fi

echo "    - mariadb network policy is valid"
