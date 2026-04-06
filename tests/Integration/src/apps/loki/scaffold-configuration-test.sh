#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "LOKI SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating loki scaffold configuration"

LOKI_ROOT="src/apps/loki"
LOKI_K8S_DIR="$LOKI_ROOT/k8s"

echo "      - checking baseline app structure"
required_paths=(
  "$LOKI_K8S_DIR"
  "$LOKI_ROOT/artifacts"
  "$LOKI_ROOT/bootstrap"
  "$LOKI_ROOT/migration"
  "$LOKI_ROOT/tofu"
  "$LOKI_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required loki scaffold path: $path"
  fi
done

echo "      - checking app-local manifests under src/apps/loki/k8s"
if ! find "$LOKI_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $LOKI_K8S_DIR"
fi

echo "      - checking helmchart.yaml manifest exists"
if [ ! -f "$LOKI_K8S_DIR/helmchart.yaml" ]; then
  fail "Missing required manifest: $LOKI_K8S_DIR/helmchart.yaml"
fi

echo "      - checking explicit NetworkPolicy manifest"
if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$LOKI_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $LOKI_K8S_DIR"
fi

echo "      - checking for forbidden manifest patterns"
if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$LOKI_K8S_DIR"; then
  fail "Found forbidden latest image tag in loki manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$LOKI_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in loki manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$LOKI_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in loki manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$LOKI_K8S_DIR"; then
  fail "Found forbidden privileged: true in loki manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$LOKI_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in loki manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:' "$LOKI_K8S_DIR"; then
  fail "Found forbidden externalIPs in loki manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalName:[[:space:]]*.+' "$LOKI_K8S_DIR"; then
  fail "Found forbidden externalName in loki manifests"
fi

echo "    - loki scaffold configuration is valid"
