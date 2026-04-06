#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VALKEY SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating valkey scaffold configuration"

VALKEY_K8S_DIR="src/apps/valkey/k8s"

# ─── Test 1: k8s directory exists ────────────────────────────────────────────

echo "      - checking src/apps/valkey/k8s/ directory exists"

if [ ! -d "$VALKEY_K8S_DIR" ]; then
  fail "Required directory does not exist: $VALKEY_K8S_DIR"
fi

# ─── Test 2: helmchart.yaml manifest exists ──────────────────────────────────

echo "      - checking helmchart.yaml manifest exists"

if [ ! -f "$VALKEY_K8S_DIR/helmchart.yaml" ]; then
  fail "Missing required manifest: $VALKEY_K8S_DIR/helmchart.yaml"
fi

# ─── Test 3: storage.yaml manifest exists ────────────────────────────────────

echo "      - checking storage.yaml manifest exists"

if [ ! -f "$VALKEY_K8S_DIR/storage.yaml" ]; then
  fail "Missing required manifest: $VALKEY_K8S_DIR/storage.yaml — persistent storage must be defined in app-local manifests"
fi

# ─── Test 4: network-policy.yaml manifest exists ─────────────────────────────

echo "      - checking network-policy.yaml manifest exists"

if [ ! -f "$VALKEY_K8S_DIR/network-policy.yaml" ]; then
  fail "Missing required manifest: $VALKEY_K8S_DIR/network-policy.yaml — deny-by-default network policy is required"
fi

# ─── Test 5: old valkey.yaml raw manifest does NOT exist ─────────────────────

echo "      - checking old valkey.yaml raw manifest has been removed"

if [ -f "$VALKEY_K8S_DIR/valkey.yaml" ]; then
  fail "Old manifest $VALKEY_K8S_DIR/valkey.yaml still exists — it must be removed after Helm migration (workload is now managed by $VALKEY_K8S_DIR/helmchart.yaml)"
fi

echo "    - valkey scaffold configuration is valid"
