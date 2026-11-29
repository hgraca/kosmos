#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "KEYCLOAK MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating keycloak manifests"

WORKLOAD="src/apps/keycloak/k8s/keycloak.yaml"
INGRESS="src/apps/keycloak/k8s/ingress.yaml"

echo "      - checking the image is pinned"
if ! grep -Eq 'image:[[:space:]]*quay\.io/keycloak/keycloak:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}([[:space:]]|$)' "$WORKLOAD"; then
  fail "keycloak must run an explicitly pinned quay.io/keycloak/keycloak release — a floating tag moves the identity provider under every client"
fi

echo "      - checking the realm is imported at startup"
if ! grep -Fq -- '--import-realm' "$WORKLOAD"; then
  fail "keycloak must start with --import-realm so the kosmos realm exists"
fi
if ! grep -Fq 'name: keycloak-realm' "$WORKLOAD"; then
  fail "the rendered realm ConfigMap must be mounted"
fi
if ! grep -Fq 'mountPath: /opt/keycloak/data/import' "$WORKLOAD"; then
  fail "the realm ConfigMap must be mounted at /opt/keycloak/data/import"
fi

echo "      - checking the database wiring"
if ! grep -Fq 'value: jdbc:postgresql://postgresql:5432/keycloak' "$WORKLOAD"; then
  fail "keycloak must use the shared postgresql service and its own database"
fi
db_refs="$(grep -c 'name: keycloak-db-credentials' "$WORKLOAD")"
if [ "$db_refs" -lt 2 ]; then
  fail "keycloak must read both the database username and password from keycloak-db-credentials"
fi

echo "      - checking credentials are secret refs, never literals"
if grep -A1 -Fq 'name: KC_DB_PASSWORD' "$WORKLOAD" | grep -Fq 'value:'; then
  fail "KC_DB_PASSWORD must be a secretKeyRef"
fi
if grep -A1 -Fq 'name: KC_BOOTSTRAP_ADMIN_PASSWORD' "$WORKLOAD" | grep -Fq 'value:'; then
  fail "KC_BOOTSTRAP_ADMIN_PASSWORD must be a secretKeyRef"
fi

echo "      - checking the issuer stays the public URL"
if ! grep -Fq 'value: https://auth.kosmos.local' "$WORKLOAD"; then
  fail "KC_HOSTNAME must be https://auth.kosmos.local so the iss claim matches"
fi
if ! grep -Fq 'value: xforwarded' "$WORKLOAD"; then
  fail "KC_PROXY_HEADERS must be xforwarded behind Traefik"
fi

echo "      - checking health probes use the management port"
for probe in started ready live; do
  if ! grep -Fq "path: /health/${probe}" "$WORKLOAD"; then
    fail "missing /health/${probe} probe"
  fi
done
if ! grep -Fq 'port: management' "$WORKLOAD"; then
  fail "health probes must use the management port"
fi

echo "      - checking hardening"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false'; do
  if ! grep -Fq "$check" "$WORKLOAD"; then
    fail "missing hardening setting: $check"
  fi
done
# The one hardening exception: the runtime rebuild writes into the image.
if ! grep -Fq 'readOnlyRootFilesystem: false' "$WORKLOAD"; then
  fail "keycloak must document its read-only-root exception explicitly"
fi
if ! grep -Fq 'cpu: 1000m' "$WORKLOAD" || ! grep -Fq 'memory: 1Gi' "$WORKLOAD"; then
  fail "keycloak must declare its resource limits"
fi

echo "      - checking the ingress"
if ! grep -Fq 'host: auth.kosmos.local' "$INGRESS"; then
  fail "ingress must route auth.kosmos.local"
fi
if ! grep -Fq 'ingressClassName: traefik' "$INGRESS"; then
  fail "ingress must use the traefik class"
fi

echo "    - keycloak manifests are valid"
