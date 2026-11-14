#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WEBSITE MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating website manifests"

WORKLOAD="src/apps/website/k8s/website.yaml"
INGRESS="src/apps/website/k8s/ingress.yaml"
POLICY="src/apps/website/k8s/network-policy.yaml"

echo "      - checking the image is the locally imported one"
if ! grep -Fq 'image: kosmos-website:local' "$WORKLOAD"; then
  fail "the website must run kosmos-website:local"
fi
if ! grep -Fq 'imagePullPolicy: Never' "$WORKLOAD"; then
  fail "a locally imported image must never be pulled from a registry"
fi

echo "      - checking hardening and probes"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false' 'cpu: 200m'; do
  if ! grep -Fq "$check" "$WORKLOAD"; then
    fail "missing setting: $check"
  fi
done
if [ "$(grep -c 'httpGet:' "$WORKLOAD")" -lt 3 ]; then
  fail "startup, readiness and liveness probes must all use httpGet"
fi

echo "      - checking both hostnames are routed"
for host in kosmos.local www.kosmos.local; do
  if ! grep -Fq "host: $host" "$INGRESS"; then
    fail "ingress must route $host"
  fi
done
if ! grep -Fq 'ingressClassName: traefik' "$INGRESS"; then
  fail "ingress must use the traefik class"
fi

echo "      - checking the network policy"
if ! grep -Eq 'port: 8080([^0-9]|$)' "$POLICY"; then
  fail "the network policy must admit the site's port"
fi
if ! grep -Fq 'port: 53' "$POLICY"; then
  fail "the network policy must allow DNS egress"
fi

echo "    - website manifests are valid"
