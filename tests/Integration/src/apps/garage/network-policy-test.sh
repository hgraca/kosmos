#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage network policy"

NETWORK_POLICY="src/apps/garage/k8s/network-policy.yaml"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "Garage network policy manifest not found: $NETWORK_POLICY"
fi

# ============================================================================
# Test 1: Default deny policy exists with both Ingress + Egress policyTypes,
#         targeting garage pods via app.kubernetes.io/name: garage
# ============================================================================
echo "      - checking default deny policy exists for garage pods"
if ! grep -Eq 'name:[[:space:]]*garage-default-deny([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing default deny policy metadata.name: garage-default-deny"
fi

if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*garage([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must target garage pods via app.kubernetes.io/name: garage"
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
# Test 2: Ingress allow rule from garage-webui pods on port 3900 (S3 API)
# ============================================================================
echo "      - checking ingress allow rule from garage-webui pods on port 3900 (S3 API)"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*garage-webui([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow ingress from app.kubernetes.io/name: garage-webui pods — garage-webui uses S3 and admin APIs"
fi

echo "      - checking ingress port 3900 is allowed (S3 API)"
if ! grep -Eq 'port:[[:space:]]*3900([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow port 3900 — Garage's S3-compatible API port for object storage operations"
fi

# ============================================================================
# Test 3: Ingress allow rule from garage-webui pods on port 3903 (admin API)
# ============================================================================
echo "      - checking ingress port 3903 is allowed (admin API)"
if ! grep -Eq 'port:[[:space:]]*3903([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow port 3903 — Garage's admin API port for bucket and key management"
fi

# ============================================================================
# Test 4: Egress for DNS port 53 (UDP + TCP) to kube-system (CoreDNS)
# ============================================================================
echo "      - checking DNS egress rule (port 53) is present"
if ! grep -Eq 'port:[[:space:]]*53([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy must allow DNS egress on port 53 — Garage needs hostname resolution"
fi

echo "      - checking DNS egress rule allows UDP protocol"
if ! grep -Eq 'protocol:[[:space:]]*UDP([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "NetworkPolicy DNS egress must include UDP protocol (DNS uses UDP by default)"
fi

# ============================================================================
# Test 3b: The drive's external storage reaches the S3 API only
# ============================================================================
echo "      - checking nextcloud reads its bucket over the S3 API only"
if ! grep -Eq 'name:[[:space:]]*garage-allow-s3-from-nextcloud([[:space:]]|$)' "$NETWORK_POLICY"; then
  fail "Missing NetworkPolicy garage-allow-s3-from-nextcloud — the drive mounts a Garage bucket"
fi
nextcloud_doc="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*garage-allow-s3-from-nextcloud/ {print}' "$NETWORK_POLICY")"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*nextcloud([[:space:]]|$)' <<<"$nextcloud_doc"; then
  fail "garage-allow-s3-from-nextcloud must select app.kubernetes.io/name: nextcloud"
fi
if ! grep -Eq 'port:[[:space:]]*3900([[:space:]]|$)' <<<"$nextcloud_doc"; then
  fail "garage-allow-s3-from-nextcloud must allow port 3900"
fi
if grep -Eq 'port:[[:space:]]*3903([[:space:]]|$)' <<<"$nextcloud_doc"; then
  fail "garage-allow-s3-from-nextcloud must not allow port 3903 — the drive does not administer Garage"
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
# Test 5: Pod selector in allow policies also matches app.kubernetes.io/name: garage
#         The label must appear at least twice (deny policy + at least one allow policy)
# ============================================================================
echo "      - checking allow policy pod selectors match app.kubernetes.io/name: garage"
match_count=$(grep -Ec 'app\.kubernetes\.io/name:[[:space:]]*garage([[:space:]]|$)' "$NETWORK_POLICY" || true)
if [ "$match_count" -lt 2 ]; then
  fail "Both NetworkPolicy resources must target pods via app.kubernetes.io/name: garage (found only $match_count occurrence(s))"
fi

echo "    - garage network policy is valid"
