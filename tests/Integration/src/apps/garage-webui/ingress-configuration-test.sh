#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE-WEBUI INGRESS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage-webui ingress configuration"

INGRESS_MANIFEST="src/apps/garage-webui/k8s/ingress.yaml"

if [ ! -f "$INGRESS_MANIFEST" ]; then
  fail "Garage-webui ingress manifest not found: $INGRESS_MANIFEST"
fi

# ============================================================================
# Test 1: Ingress kind is present
# ============================================================================
echo "      - checking Ingress kind is present"
if ! grep -Eq 'kind:[[:space:]]*Ingress([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress kind not found in $INGRESS_MANIFEST"
fi

# ============================================================================
# Test 2: ingressClassName: traefik is set
#         Explicit ingress class wiring is mandatory — without it, Traefik silently
#         ignores the Ingress resource and returns 404.
# ============================================================================
echo "      - checking explicit ingressClassName: traefik is set"
if ! grep -Eq '^[[:space:]]*ingressClassName:[[:space:]]*traefik([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress must set spec.ingressClassName: traefik — without explicit class, Traefik silently ignores the Ingress resource"
fi

# ============================================================================
# Test 3: Traefik TLS annotations are present
# ============================================================================
echo "      - checking Traefik entrypoints annotation: websecure"
if ! grep -Eq 'traefik\.ingress\.kubernetes\.io/router\.entrypoints:[[:space:]]*websecure([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress must have annotation traefik.ingress.kubernetes.io/router.entrypoints: websecure — required for HTTPS routing"
fi

echo "      - checking Traefik TLS annotation: true"
if ! grep -Eq 'traefik\.ingress\.kubernetes\.io/router\.tls:[[:space:]]*"?true"?([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress must have annotation traefik.ingress.kubernetes.io/router.tls: \"true\" — required to enable TLS termination at Traefik"
fi

# ============================================================================
# Test 4: Host rule is garage.kosmos.local
# ============================================================================
echo "      - checking host rule is garage.kosmos.local"
if ! grep -Eq '^[[:space:]]*-[[:space:]]*host:[[:space:]]*garage\.kosmos\.local([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress host rule must be garage.kosmos.local"
fi

# ============================================================================
# Test 5: Backend service is garage-webui on port 3909
# ============================================================================
echo "      - checking backend service name is garage-webui"
if ! grep -Eq 'name:[[:space:]]*garage-webui([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress backend service must be named 'garage-webui'"
fi

echo "      - checking backend service port is 3909"
if ! grep -Eq 'number:[[:space:]]*3909([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress backend service port must be 3909 — Garage Web UI's HTTP port"
fi

# ============================================================================
# Test 6: Label app.kubernetes.io/name: garage-webui is present
# ============================================================================
echo "      - checking label app.kubernetes.io/name: garage-webui is present"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*garage-webui([[:space:]]|$)' "$INGRESS_MANIFEST"; then
  fail "Ingress must have label app.kubernetes.io/name: garage-webui — required for consistent labelling and NetworkPolicy selector compatibility"
fi

echo "    - garage-webui ingress configuration is valid"
