#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK TRAEFIK INGRESS CLASS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik traefik ingress class wiring"

AUTHENTIK_INGRESS_MANIFEST="src/apps/authentik/k8s/ingress.yaml"

if [ ! -f "$AUTHENTIK_INGRESS_MANIFEST" ]; then
  fail "Missing Authentik ingress manifest: $AUTHENTIK_INGRESS_MANIFEST"
fi

echo "      - checking ingress host and backend route"
if ! grep -Eq '^[[:space:]]*-[[:space:]]*host:[[:space:]]*authentik\.kosmos\.local([[:space:]]|$)' "$AUTHENTIK_INGRESS_MANIFEST"; then
  fail "Ingress host authentik.kosmos.local is missing or misconfigured"
fi

if ! awk '
  BEGIN {
    inside_authentik_host = 0
    inside_backend = 0
    inside_service = 0
    backend_service_name_ok = 0
    backend_service_port_ok = 0
    backend_mapping_ok = 0
  }

  /^[[:space:]]*-[[:space:]]*host:[[:space:]]*authentik\.kosmos\.local([[:space:]]|$)/ {
    inside_authentik_host = 1
    inside_backend = 0
    inside_service = 0
    backend_service_name_ok = 0
    backend_service_port_ok = 0
    next
  }

  inside_authentik_host && /^[[:space:]]*-[[:space:]]*host:[[:space:]]*/ {
    inside_authentik_host = 0
    inside_backend = 0
    inside_service = 0
    backend_service_name_ok = 0
    backend_service_port_ok = 0
  }

  inside_authentik_host && /^[[:space:]]*backend:[[:space:]]*$/ {
    inside_backend = 1
    inside_service = 0
    backend_service_name_ok = 0
    backend_service_port_ok = 0
    next
  }

  inside_backend && /^[[:space:]]*service:[[:space:]]*$/ {
    inside_service = 1
    next
  }

  inside_service && /^[[:space:]]*name:[[:space:]]*authentik([[:space:]]|$)/ {
    backend_service_name_ok = 1
    next
  }

  inside_service && /^[[:space:]]*number:[[:space:]]*80([[:space:]]|$)/ {
    backend_service_port_ok = 1
    next
  }

  inside_backend && /^[[:space:]]*-[[:space:]]*path:[[:space:]]*/ {
    if (backend_service_name_ok && backend_service_port_ok) {
      backend_mapping_ok = 1
      exit 0
    }

    inside_backend = 0
    inside_service = 0
    backend_service_name_ok = 0
    backend_service_port_ok = 0
  }

  END {
    if (inside_backend && backend_service_name_ok && backend_service_port_ok) {
      backend_mapping_ok = 1
    }

    exit backend_mapping_ok ? 0 : 1
  }
' "$AUTHENTIK_INGRESS_MANIFEST"; then
  fail "Ingress backend must map host authentik.kosmos.local path to service authentik on port 80"
fi

echo "      - checking explicit traefik ingress-class wiring"
has_ingress_class_name="false"
has_ingress_class_annotation="false"

if grep -Eq '^[[:space:]]*ingressClassName:[[:space:]]*' "$AUTHENTIK_INGRESS_MANIFEST"; then
  has_ingress_class_name="true"
  if ! grep -Eq '^[[:space:]]*ingressClassName:[[:space:]]*"?traefik"?([[:space:]]|$)' "$AUTHENTIK_INGRESS_MANIFEST"; then
    fail "spec.ingressClassName must be traefik"
  fi
fi

if grep -Eq '^[[:space:]]*kubernetes\.io/ingress\.class:[[:space:]]*' "$AUTHENTIK_INGRESS_MANIFEST"; then
  has_ingress_class_annotation="true"
  if ! grep -Eq '^[[:space:]]*kubernetes\.io/ingress\.class:[[:space:]]*"?traefik"?([[:space:]]|$)' "$AUTHENTIK_INGRESS_MANIFEST"; then
    fail "metadata.annotations.kubernetes.io/ingress.class must be traefik"
  fi
fi

if [ "$has_ingress_class_name" = "false" ] && [ "$has_ingress_class_annotation" = "false" ]; then
  fail "Ingress must explicitly declare Traefik ingress class (spec.ingressClassName or kubernetes.io/ingress.class annotation)"
fi

echo "    - authentik traefik ingress class wiring is valid"
