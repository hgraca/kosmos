#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MAILPIT MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mailpit manifests"

WORKLOAD="src/apps/mailpit/k8s/mailpit.yaml"
INGRESS="src/apps/mailpit/k8s/ingress.yaml"
POLICY="src/apps/mailpit/k8s/network-policy.yaml"

echo "      - checking both ports are exposed"
for port in 1025 8025; do
  if ! grep -Eq "containerPort: $port([^0-9]|$)" "$WORKLOAD"; then
    fail "mailpit must expose port $port"
  fi
done

echo "      - checking hardening and probes"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false' 'readOnlyRootFilesystem: true'; do
  if ! grep -Fq "$check" "$WORKLOAD"; then
    fail "missing hardening setting: $check"
  fi
done
if [ "$(grep -c 'Probe:' "$WORKLOAD")" -lt 3 ]; then
  fail "startup, readiness and liveness probes are required"
fi

echo "      - checking the UI is routed"
if ! grep -Fq 'host: mailpit.kosmos.local' "$INGRESS"; then
  fail "ingress must route mailpit.kosmos.local"
fi
if ! grep -Fq 'number: 8025' "$INGRESS"; then
  fail "ingress must target the web UI port"
fi

echo "      - checking the network policy"
if ! grep -Fq 'port: 1025' "$POLICY"; then
  fail "the policy must admit SMTP"
fi
if ! grep -Fq 'port: 8025' "$POLICY"; then
  fail "the policy must admit the UI"
fi

echo "    - mailpit manifests are valid"
