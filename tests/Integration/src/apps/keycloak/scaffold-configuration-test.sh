#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "KEYCLOAK SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating keycloak scaffold configuration"

KEYCLOAK_ROOT="src/apps/keycloak"
KEYCLOAK_K8S_DIR="$KEYCLOAK_ROOT/k8s"

echo "      - checking baseline app structure"
required_paths=(
  "$KEYCLOAK_K8S_DIR/keycloak.yaml"
  "$KEYCLOAK_K8S_DIR/ingress.yaml"
  "$KEYCLOAK_K8S_DIR/network-policy.yaml"
  "$KEYCLOAK_ROOT/config/kosmos-realm.json"
  "$KEYCLOAK_ROOT/scripts/set-secrets.sh"
  "$KEYCLOAK_ROOT/scripts/set-config.sh"
  "$KEYCLOAK_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required keycloak scaffold path: $path"
  fi
done

echo "      - checking the hooks the Makefile runs are executable"
for script in set-secrets.sh set-config.sh; do
  if [ ! -x "$KEYCLOAK_ROOT/scripts/$script" ]; then
    fail "$KEYCLOAK_ROOT/scripts/$script must be executable — the Makefile skips non-executable hooks"
  fi
done

echo "      - checking for forbidden manifest patterns"
forbidden=(
  'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)'
  'hostNetwork:[[:space:]]*true([[:space:]]|$)'
  'hostPort:[[:space:]]*[0-9]+'
  'privileged:[[:space:]]*true([[:space:]]|$)'
  'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)'
  'externalIPs:'
  'externalName:[[:space:]]*.+'
)

for pattern in "${forbidden[@]}"; do
  if grep -R --include="*.yaml" --include="*.yml" -Eq "$pattern" "$KEYCLOAK_K8S_DIR"; then
    fail "Found forbidden pattern in keycloak manifests: $pattern"
  fi
done

echo "    - keycloak scaffold configuration is valid"
