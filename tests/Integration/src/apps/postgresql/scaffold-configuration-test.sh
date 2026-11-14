#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "POSTGRESQL SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating postgresql scaffold configuration"

POSTGRESQL_ROOT="src/apps/postgresql"
POSTGRESQL_K8S_DIR="$POSTGRESQL_ROOT/k8s"

echo "      - checking baseline app structure"
required_paths=(
  "$POSTGRESQL_K8S_DIR"
  "$POSTGRESQL_ROOT/scripts/set-secrets.sh"
  "$POSTGRESQL_ROOT/scripts/bootstrap.sh"
  "$POSTGRESQL_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required postgresql scaffold path: $path"
  fi
done

echo "      - checking the hooks the Makefile runs are executable"
for script in set-secrets.sh bootstrap.sh; do
  if [ ! -x "$POSTGRESQL_ROOT/scripts/$script" ]; then
    fail "$POSTGRESQL_ROOT/scripts/$script must be executable — the Makefile skips non-executable hooks"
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
  if grep -R --include="*.yaml" --include="*.yml" -Eq "$pattern" "$POSTGRESQL_K8S_DIR"; then
    fail "Found forbidden pattern in postgresql manifests: $pattern"
  fi
done

echo "      - checking no Ingress exists (the database is internal-only)"
if grep -R --include="*.yaml" --include="*.yml" -Eq 'kind:[[:space:]]*Ingress([[:space:]]|$)' "$POSTGRESQL_K8S_DIR"; then
  fail "Found an Ingress in postgresql manifests — the database must not be publicly routed"
fi

echo "    - postgresql scaffold configuration is valid"
