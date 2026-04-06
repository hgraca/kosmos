#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WORDPRESS INGRESS CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating wordpress ingress.yaml configuration"

INGRESS_PATH="src/apps/wordpress/k8s/ingress.yaml"
WORDPRESS_MANIFEST_PATH="src/apps/wordpress/k8s/wordpress.yaml"

# ─── Test 1: ingress.yaml exists ────────────────────────────────────────────

echo "      - checking ingress.yaml exists"

if [ ! -f "$INGRESS_PATH" ]; then
  fail "File does not exist at $INGRESS_PATH"
fi

ingress_content="$(cat "$INGRESS_PATH")"

# ─── Test 2: file contains apiVersion: networking.k8s.io/v1 ─────────────────

echo "      - checking file contains apiVersion: networking.k8s.io/v1"

if ! grep -Fq 'apiVersion: networking.k8s.io/v1' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'apiVersion: networking.k8s.io/v1'"
fi

# ─── Test 3: file contains kind: Ingress ────────────────────────────────────

echo "      - checking file contains kind: Ingress"

if ! grep -Fq 'kind: Ingress' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'kind: Ingress'"
fi

# ─── Test 4: file contains name: wordpress ──────────────────────────────────

echo "      - checking file contains name: wordpress"

if ! grep -Fq 'name: wordpress' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'name: wordpress'"
fi

# ─── Test 5: file contains namespace: kosmos ────────────────────────────────

echo "      - checking file contains namespace: kosmos"

if ! grep -Fq 'namespace: kosmos' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'namespace: kosmos'"
fi

# ─── Test 6: file contains app.kubernetes.io/name: wordpress label ──────────

echo "      - checking file contains app.kubernetes.io/name: wordpress label"

if ! grep -Fq 'app.kubernetes.io/name: wordpress' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'app.kubernetes.io/name: wordpress' label"
fi

# ─── Test 7: file contains ingressClassName: traefik ────────────────────────

echo "      - checking file contains ingressClassName: traefik"

if ! grep -Fq 'ingressClassName: traefik' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'ingressClassName: traefik' — explicit ingress class wiring is required for Traefik to discover this route"
fi

# ─── Test 8: file contains Traefik TLS annotations ──────────────────────────

echo "      - checking file contains Traefik TLS annotations"

if ! grep -Fq 'traefik.ingress.kubernetes.io/router.entrypoints: websecure' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'traefik.ingress.kubernetes.io/router.entrypoints: websecure'"
fi

if ! grep -Fq 'traefik.ingress.kubernetes.io/router.tls: "true"' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'traefik.ingress.kubernetes.io/router.tls: \"true\"'"
fi

# ─── Test 9: file contains host kosmos.local rule ───────────────────────────

echo "      - checking file contains host: kosmos.local rule"

if ! grep -Fq 'host: kosmos.local' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'host: kosmos.local' rule"
fi

# ─── Test 10: file contains host www.kosmos.local rule ──────────────────────

echo "      - checking file contains host: www.kosmos.local rule"

if ! grep -Fq 'host: www.kosmos.local' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain 'host: www.kosmos.local' rule"
fi

# ─── Test 11: file contains backend service wordpress on port 80 ─────────────

echo "      - checking file contains backend service wordpress on port 80"

if ! grep -Fq 'name: wordpress' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain backend service 'name: wordpress'"
fi

if ! grep -Fq 'number: 80' <<<"$ingress_content"; then
  fail "$INGRESS_PATH does not contain backend port 'number: 80'"
fi

# ─── Test 12: wordpress.yaml does NOT contain kind: Ingress ─────────────────

echo "      - checking wordpress.yaml does NOT contain kind: Ingress (ingress extracted)"

wordpress_content="$(cat "$WORDPRESS_MANIFEST_PATH")"

if grep -Fq 'kind: Ingress' <<<"$wordpress_content"; then
  fail "$WORDPRESS_MANIFEST_PATH still contains 'kind: Ingress' — the Ingress resource must be extracted to $INGRESS_PATH"
fi

# ─── Test 13: wordpress.yaml still contains kind: Service ───────────────────

echo "      - checking wordpress.yaml still contains kind: Service (service preserved)"

if ! grep -Fq 'kind: Service' <<<"$wordpress_content"; then
  fail "$WORDPRESS_MANIFEST_PATH does not contain 'kind: Service' — the Service resource must remain in wordpress.yaml"
fi

# ─── Test 14: wordpress.yaml still contains kind: Deployment ────────────────

echo "      - checking wordpress.yaml still contains kind: Deployment (deployment preserved)"

if ! grep -Fq 'kind: Deployment' <<<"$wordpress_content"; then
  fail "$WORDPRESS_MANIFEST_PATH does not contain 'kind: Deployment' — the Deployment resource must remain in wordpress.yaml"
fi

echo "    - wordpress ingress.yaml configuration is valid"
