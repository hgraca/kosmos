#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VALKEY STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating valkey storage configuration"

# ─── Test 1: Valkey storage manifest exists ──────────────────────────────────

echo "      - checking for valkey storage manifest"

if [ ! -f "src/apps/valkey/k8s/storage.yaml" ]; then
  fail "Valkey storage manifest (src/apps/valkey/k8s/storage.yaml) does not exist"
fi

storage_content=$(cat src/apps/valkey/k8s/storage.yaml)

# ─── Test 2: storage.yaml defines a PersistentVolumeClaim ────────────────────

echo "      - checking valkey storage manifest defines a PersistentVolumeClaim"

if ! echo "$storage_content" | grep -q "kind: PersistentVolumeClaim"; then
  fail "Valkey storage manifest does not define a PersistentVolumeClaim resource"
fi

# ─── Test 3: PVC name matches valkey-data-pvc ────────────────────────────────

echo "      - checking PVC is named valkey-data-pvc"

if ! echo "$storage_content" | grep -q "name: valkey-data-pvc"; then
  fail "Valkey PVC must be named 'valkey-data-pvc' — helmchart.yaml references it via existingClaim"
fi

# ─── Test 4: helmchart.yaml references the PVC via existingClaim ─────────────

echo "      - checking helmchart.yaml references valkey-data-pvc via existingClaim"

if [ ! -f "src/apps/valkey/k8s/helmchart.yaml" ]; then
  fail "helmchart.yaml does not exist at src/apps/valkey/k8s/helmchart.yaml"
fi

if ! grep -q "existingClaim: valkey-data-pvc" "src/apps/valkey/k8s/helmchart.yaml"; then
  fail "helmchart.yaml does not reference 'existingClaim: valkey-data-pvc' — Helm migration must reuse the pre-existing PVC to preserve data"
fi

# ─── Test 5: storage.yaml defines a PersistentVolume ────────────────────────

echo "      - checking valkey storage manifest defines a PersistentVolume"

if ! echo "$storage_content" | grep -q "kind: PersistentVolume"; then
  fail "Valkey storage manifest does not define a PersistentVolume resource"
fi

# ─── Test 6: PV uses app.kubernetes.io/name: valkey label ───────────────────

echo "      - checking PV uses app.kubernetes.io/name: valkey label"

if ! echo "$storage_content" | grep -q "app.kubernetes.io/name: valkey"; then
  fail "Valkey PV must carry 'app.kubernetes.io/name: valkey' label for consistent label selectors"
fi

# ─── Test 7: PVC uses ReadWriteOnce access mode ──────────────────────────────

echo "      - checking PVC uses ReadWriteOnce access mode"

if ! echo "$storage_content" | grep -q "ReadWriteOnce"; then
  fail "Valkey PVC must use ReadWriteOnce access mode — single-node StatefulSet storage"
fi

echo "    - valkey storage configuration is valid"
