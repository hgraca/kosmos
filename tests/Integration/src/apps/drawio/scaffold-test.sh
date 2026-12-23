#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "DRAWIO SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the self-hosted diagrams.net editor app"

for file in \
  src/apps/drawio/README.md \
  src/apps/drawio/k8s/workload.yaml \
  src/apps/drawio/k8s/ingress.yaml \
  src/apps/drawio/k8s/network-policy.yaml; do
  [ -f "$file" ] || fail "missing $file"
done

echo "      - checking the editor image is pinned by digest"
WORKLOAD="src/apps/drawio/k8s/workload.yaml"
grep -Eq 'image: docker\.io/jgraph/drawio:32\.8\.8@sha256:[0-9a-f]{64}' "$WORKLOAD" ||
  fail "the editor must run the pinned diagrams.net image"
grep -Fq 'containerPort: 8080' "$WORKLOAD" ||
  fail "the editor listens on the container's 8080"
grep -Fq 'DRAWIO_BASE_URL' "$WORKLOAD" ||
  fail "the embedded editor needs its base URL pinned"

echo "      - checking the hostname and the security headers"
INGRESS="src/apps/drawio/k8s/ingress.yaml"
grep -Fq 'host: drawio.${PLATFORM_DOMAIN}' "$INGRESS" ||
  fail "the editor answers on drawio.talos-cloud.local"
grep -Fq 'talos-cloud-security-headers@kubernetescrd' "$INGRESS" ||
  fail "the editor ingress carries the platform security headers"

echo "      - checking the editor is fenced to the ingress and reaches nothing"
POLICY="src/apps/drawio/k8s/network-policy.yaml"
grep -Fq 'name: drawio-default-deny' "$POLICY" ||
  fail "the policy must deny by default"
grep -Fq 'app.kubernetes.io/name: traefik' "$POLICY" ||
  fail "only the ingress controller may reach the editor"
if grep -Eq '^[[:space:]]*egress:' "$POLICY"; then
  fail "the offline editor needs no egress; an allowance is an unused door"
fi

echo "      - checking the editor pod carries the namespace posture"
grep -Fq 'seccompProfile:' "$WORKLOAD" || fail "the workload needs a seccomp profile"
grep -Fq 'runAsNonRoot: true' "$WORKLOAD" || fail "the workload must run as non-root"

echo "    - the self-hosted diagrams.net editor app is valid"
