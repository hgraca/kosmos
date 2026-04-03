#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage scaffold configuration"

GARAGE_ROOT="src/apps/garage"
GARAGE_K8S_DIR="$GARAGE_ROOT/k8s"

echo "      - checking baseline app structure"
required_paths=(
  "$GARAGE_K8S_DIR"
  "$GARAGE_ROOT/artifacts"
  "$GARAGE_ROOT/bootstrap"
  "$GARAGE_ROOT/migration"
  "$GARAGE_ROOT/scripts"
  "$GARAGE_ROOT/tofu"
  "$GARAGE_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required garage scaffold path: $path"
  fi
done

echo "      - checking app-local manifests under src/apps/garage/k8s"
if ! find "$GARAGE_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $GARAGE_K8S_DIR"
fi

echo "      - checking garage.yaml manifest exists"
if [ ! -f "$GARAGE_K8S_DIR/garage.yaml" ]; then
  fail "Missing required manifest: $GARAGE_K8S_DIR/garage.yaml"
fi

echo "      - checking explicit NetworkPolicy manifest"
if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$GARAGE_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $GARAGE_K8S_DIR"
fi

echo "      - checking no Ingress resource exists (garage is internal-only, no public route)"
if grep -R --include="*.yaml" --include="*.yml" -Eq 'kind:[[:space:]]*Ingress([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden Ingress resource in garage manifests — Garage is an internal S3 service, not publicly routed"
fi

echo "      - checking for forbidden manifest patterns"
if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden latest image tag in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden privileged: true in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden externalIPs in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalName:[[:space:]]*.+' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden externalName in garage manifests"
fi

echo "    - garage scaffold configuration is valid"
