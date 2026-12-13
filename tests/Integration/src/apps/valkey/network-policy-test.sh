#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VALKEY NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating valkey network policy"

NETWORK_POLICY="src/apps/valkey/k8s/network-policy.yaml"
WORKLOAD="src/apps/valkey/k8s/valkey.yaml"

if [ ! -f "$NETWORK_POLICY" ]; then
  fail "Valkey network policy manifest not found: $NETWORK_POLICY"
fi

echo "      - checking the default deny covers ingress and egress"
grep -Eq 'kind:[[:space:]]*NetworkPolicy([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "manifest must declare NetworkPolicy resources"
grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*valkey([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "policies must select the valkey pods"
grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "the default deny must include Ingress"
grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$NETWORK_POLICY" ||
  fail "the default deny must include Egress"

echo "      - checking exactly one consumer is admitted"
if ! grep -Fq 'app.kubernetes.io/name: nextcloud' "$NETWORK_POLICY"; then
  fail "Nextcloud is the consumer; its pods must be admitted"
fi
grep -Eq 'port: 6379' "$NETWORK_POLICY" || fail "the allow rule must open 6379, not every port"

# A policy without a podSelector in a `from` would admit every namespace, which
# is the unused-door failure this project treats as a defect rather than a
# shortcut.
if grep -Eq 'namespaceSelector:' "$NETWORK_POLICY"; then
  fail "consumers are admitted by pod, not by namespace"
fi

echo "      - checking the workload declares the port the policy opens"
grep -Fq 'port: 6379' "$WORKLOAD" || fail "the workload must expose 6379"

echo "      - checking the ACL admits the key prefix a session handler writes"
grep -Fq '_VALKEY_KEY_PATTERNS' src/apps/valkey/scripts/set-secrets.sh ||
  fail "the ACL generator must support extra key patterns a consumer cannot rename"

echo "    - valkey network-policy.yaml configuration is valid"
