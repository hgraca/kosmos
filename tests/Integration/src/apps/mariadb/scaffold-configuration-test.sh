#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MARIADB SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mariadb scaffold configuration"

MARIADB_ROOT="src/apps/mariadb"
MARIADB_K8S_DIR="$MARIADB_ROOT/k8s"

# ─── Test 1: Required directories and README exist ───────────────────────────

echo "      - checking baseline app structure"

required_paths=(
  "$MARIADB_K8S_DIR"
  "$MARIADB_ROOT/migration"
  "$MARIADB_ROOT/scripts"
  "$MARIADB_ROOT/tofu"
  "$MARIADB_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required mariadb scaffold path: $path"
  fi
done

# ─── Test 2: App-local Kubernetes manifests exist ────────────────────────────

echo "      - checking app-local manifests under src/apps/mariadb/k8s"

if ! find "$MARIADB_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $MARIADB_K8S_DIR"
fi

# ─── Test 3: helmchart.yaml manifest exists ──────────────────────────────────

echo "      - checking helmchart.yaml manifest exists"

if [ ! -f "$MARIADB_K8S_DIR/helmchart.yaml" ]; then
  fail "Missing required manifest: $MARIADB_K8S_DIR/helmchart.yaml"
fi

# ─── Test 4: NetworkPolicy manifest exists ───────────────────────────────────

echo "      - checking explicit NetworkPolicy manifest"

if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$MARIADB_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $MARIADB_K8S_DIR — deny-by-default network policy is required"
fi

# ─── Test 5: Forbidden manifest patterns — hardening guardrails ──────────────

echo "      - checking for forbidden manifest patterns"

if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$MARIADB_K8S_DIR"; then
  fail "Found forbidden latest image tag in mariadb manifests — all images must use pinned tags"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$MARIADB_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in mariadb manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$MARIADB_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in mariadb manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$MARIADB_K8S_DIR"; then
  fail "Found forbidden privileged: true in mariadb manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$MARIADB_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in mariadb manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:' "$MARIADB_K8S_DIR"; then
  fail "Found forbidden externalIPs in mariadb manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalName:[[:space:]]*.+' "$MARIADB_K8S_DIR"; then
  fail "Found forbidden externalName in mariadb manifests"
fi

echo "    - mariadb scaffold configuration is valid"
