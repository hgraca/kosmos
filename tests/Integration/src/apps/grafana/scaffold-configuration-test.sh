#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GRAFANA SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating grafana scaffold configuration"

GRAFANA_ROOT="src/apps/grafana"
GRAFANA_K8S_DIR="$GRAFANA_ROOT/k8s"

# ============================================================================
# Test 1: Required directories and README exist
# ============================================================================
echo "      - checking baseline app structure"
required_paths=(
  "$GRAFANA_K8S_DIR"
  "$GRAFANA_ROOT/artifacts"
  "$GRAFANA_ROOT/bootstrap"
  "$GRAFANA_ROOT/migration"
  "$GRAFANA_ROOT/scripts"
  "$GRAFANA_ROOT/tofu"
  "$GRAFANA_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required grafana scaffold path: $path"
  fi
done

# ============================================================================
# Test 2: App-local Kubernetes manifests exist
# ============================================================================
echo "      - checking app-local manifests under src/apps/grafana/k8s"
if ! find "$GRAFANA_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $GRAFANA_K8S_DIR"
fi

# ============================================================================
# Test 3: helmchart.yaml manifest exists
# ============================================================================
echo "      - checking helmchart.yaml manifest exists"
if [ ! -f "$GRAFANA_K8S_DIR/helmchart.yaml" ]; then
  fail "Missing required manifest: $GRAFANA_K8S_DIR/helmchart.yaml"
fi

# ============================================================================
# Test 4: ingress.yaml manifest exists
# ============================================================================
echo "      - checking ingress.yaml manifest exists"
if [ ! -f "$GRAFANA_K8S_DIR/ingress.yaml" ]; then
  fail "Missing required manifest: $GRAFANA_K8S_DIR/ingress.yaml"
fi

# ============================================================================
# Test 5: NetworkPolicy manifest exists
# ============================================================================
echo "      - checking explicit NetworkPolicy manifest"
if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$GRAFANA_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $GRAFANA_K8S_DIR"
fi

# ============================================================================
# Test 6: Forbidden manifest patterns — hardening guardrails
# ============================================================================
echo "      - checking for forbidden manifest patterns"

if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$GRAFANA_K8S_DIR"; then
  fail "Found forbidden latest image tag in grafana manifests — all images must use pinned tags"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$GRAFANA_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in grafana manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$GRAFANA_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in grafana manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$GRAFANA_K8S_DIR"; then
  fail "Found forbidden privileged: true in grafana manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$GRAFANA_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in grafana manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:' "$GRAFANA_K8S_DIR"; then
  fail "Found forbidden externalIPs in grafana manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalName:[[:space:]]*.+' "$GRAFANA_K8S_DIR"; then
  fail "Found forbidden externalName in grafana manifests"
fi

echo "    - grafana scaffold configuration is valid"
