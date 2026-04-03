#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE-WEBUI SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage-webui scaffold configuration"

GARAGE_WEBUI_ROOT="src/apps/garage-webui"
GARAGE_WEBUI_K8S_DIR="$GARAGE_WEBUI_ROOT/k8s"

# ============================================================================
# Test 1: Required directories and README exist
# ============================================================================
echo "      - checking baseline app structure"
required_paths=(
  "$GARAGE_WEBUI_K8S_DIR"
  "$GARAGE_WEBUI_ROOT/artifacts"
  "$GARAGE_WEBUI_ROOT/bootstrap"
  "$GARAGE_WEBUI_ROOT/migration"
  "$GARAGE_WEBUI_ROOT/scripts"
  "$GARAGE_WEBUI_ROOT/tofu"
  "$GARAGE_WEBUI_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required garage-webui scaffold path: $path"
  fi
done

# ============================================================================
# Test 2: App-local Kubernetes manifests exist
# ============================================================================
echo "      - checking app-local manifests under src/apps/garage-webui/k8s"
if ! find "$GARAGE_WEBUI_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $GARAGE_WEBUI_K8S_DIR"
fi

# ============================================================================
# Test 3: garage-webui.yaml manifest exists
# ============================================================================
echo "      - checking garage-webui.yaml manifest exists"
if [ ! -f "$GARAGE_WEBUI_K8S_DIR/garage-webui.yaml" ]; then
  fail "Missing required manifest: $GARAGE_WEBUI_K8S_DIR/garage-webui.yaml"
fi

# ============================================================================
# Test 4: ingress.yaml manifest exists
# ============================================================================
echo "      - checking ingress.yaml manifest exists"
if [ ! -f "$GARAGE_WEBUI_K8S_DIR/ingress.yaml" ]; then
  fail "Missing required manifest: $GARAGE_WEBUI_K8S_DIR/ingress.yaml"
fi

# ============================================================================
# Test 5: NetworkPolicy manifest exists
# ============================================================================
echo "      - checking explicit NetworkPolicy manifest"
if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$GARAGE_WEBUI_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $GARAGE_WEBUI_K8S_DIR"
fi

# ============================================================================
# Test 6: Forbidden manifest patterns — hardening guardrails
# ============================================================================
echo "      - checking for forbidden manifest patterns"

if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$GARAGE_WEBUI_K8S_DIR"; then
  fail "Found forbidden latest image tag in garage-webui manifests — all images must use pinned tags"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$GARAGE_WEBUI_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in garage-webui manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$GARAGE_WEBUI_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in garage-webui manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$GARAGE_WEBUI_K8S_DIR"; then
  fail "Found forbidden privileged: true in garage-webui manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$GARAGE_WEBUI_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in garage-webui manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:' "$GARAGE_WEBUI_K8S_DIR"; then
  fail "Found forbidden externalIPs in garage-webui manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalName:[[:space:]]*.+' "$GARAGE_WEBUI_K8S_DIR"; then
  fail "Found forbidden externalName in garage-webui manifests"
fi

echo "    - garage-webui scaffold configuration is valid"
