#!/usr/bin/env bash
# Garage is only the local/demo backend behind the S3 gateway: the gateway's
# pod alone reaches its administration and S3 ports, and the console keeps its
# operator view. Members and the platform's services never talk to it directly.

set -euo pipefail

fail() {
  echo "GARAGE NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage network policy"

NETWORK_POLICY="src/apps/garage/k8s/network-policy.yaml"
[ -f "$NETWORK_POLICY" ] || fail "Garage network policy manifest not found: $NETWORK_POLICY"

echo "      - checking default deny policy exists for garage pods"
grep -Eq 'name:[[:space:]]*garage-default-deny([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "Missing default deny policy metadata.name: garage-default-deny"
grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*garage([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "NetworkPolicy must target garage pods via app.kubernetes.io/name: garage"
grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "Default deny NetworkPolicy is missing Ingress policyType"
grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "Default deny NetworkPolicy is missing Egress policyType"

echo "      - checking the gateway is admitted on both APIs"
grep -Fq 'app.kubernetes.io/name: s3-gateway' "$NETWORK_POLICY" ||
  fail "NetworkPolicy must admit app.kubernetes.io/name: s3-gateway"
grep -Eq 'port:[[:space:]]*3900([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "NetworkPolicy must allow port 3900 — Garage's S3 API"
grep -Eq 'port:[[:space:]]*3903([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "NetworkPolicy must allow port 3903 — Garage's admin API"

echo "      - checking the console keeps its operator view"
grep -Fq 'app.kubernetes.io/name: garage-webui' "$NETWORK_POLICY" ||
  fail "NetworkPolicy must admit garage-webui"

echo "      - checking members and platform services no longer reach Garage"
for peer in nextcloud sites-importer sites-storage seeder; do
  if grep -Fq "app.kubernetes.io/name: ${peer}" "$NETWORK_POLICY"; then
    fail "Garage must not admit ${peer} directly; it goes through the S3 gateway"
  fi
done

echo "      - checking DNS egress"
grep -Eq 'port:[[:space:]]*53([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "NetworkPolicy must allow DNS egress on port 53"
grep -Eq 'protocol:[[:space:]]*UDP([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "NetworkPolicy DNS egress must include UDP"
grep -Eq 'protocol:[[:space:]]*TCP([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "NetworkPolicy DNS egress must include TCP"
grep -Fq 'kubernetes.io/metadata.name: kube-system' "$NETWORK_POLICY" ||
  fail "NetworkPolicy DNS egress must be scoped to kube-system"

echo "    - garage network policy is valid"
