#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VECTOR SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating vector scaffold configuration"

VECTOR_ROOT="src/apps/vector"
VECTOR_K8S_DIR="$VECTOR_ROOT/k8s"

echo "      - checking baseline app structure"
required_paths=(
  "$VECTOR_K8S_DIR"
  "$VECTOR_ROOT/artifacts"
  "$VECTOR_ROOT/bootstrap"
  "$VECTOR_ROOT/migration"
  "$VECTOR_ROOT/tofu"
  "$VECTOR_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required vector scaffold path: $path"
  fi
done

echo "      - checking app-local manifests under src/apps/vector/k8s"
if ! find "$VECTOR_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $VECTOR_K8S_DIR"
fi

echo "      - checking helmchart.yaml manifest exists"
if [ ! -f "$VECTOR_K8S_DIR/helmchart.yaml" ]; then
  fail "Missing required manifest: $VECTOR_K8S_DIR/helmchart.yaml"
fi

echo "      - checking explicit NetworkPolicy manifest"
if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$VECTOR_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $VECTOR_K8S_DIR"
fi

echo "      - checking for forbidden manifest patterns"
if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$VECTOR_K8S_DIR"; then
  fail "Found forbidden latest image tag in vector manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$VECTOR_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in vector manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$VECTOR_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in vector manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$VECTOR_K8S_DIR"; then
  fail "Found forbidden privileged: true in vector manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$VECTOR_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in vector manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:' "$VECTOR_K8S_DIR"; then
  fail "Found forbidden externalIPs in vector manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalName:[[:space:]]*.+' "$VECTOR_K8S_DIR"; then
  fail "Found forbidden externalName in vector manifests"
fi

echo "    - vector scaffold configuration is valid"
