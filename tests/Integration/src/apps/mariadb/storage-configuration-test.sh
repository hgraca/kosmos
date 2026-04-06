#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "MARIADB STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mariadb storage configuration"

# ─── Test 1: MariaDB storage manifest exists ─────────────────────────────────

echo "      - checking for mariadb storage manifest"

if [ ! -f "src/apps/mariadb/k8s/storage.yaml" ]; then
  fail "MariaDB storage manifest (src/apps/mariadb/k8s/storage.yaml) does not exist"
fi

# ─── Test 2: storage.yaml defines a PersistentVolumeClaim ────────────────────

echo "      - checking mariadb storage manifest defines a PersistentVolumeClaim"

storage_content=$(cat src/apps/mariadb/k8s/storage.yaml)

if ! echo "$storage_content" | grep -q "kind: PersistentVolumeClaim"; then
  fail "MariaDB storage manifest does not define a PersistentVolumeClaim resource"
fi

# ─── Test 3: PVC name matches mariadb-data-pvc ───────────────────────────────

echo "      - checking PVC is named mariadb-data-pvc"

if ! echo "$storage_content" | grep -q "name: mariadb-data-pvc"; then
  fail "MariaDB PVC must be named 'mariadb-data-pvc' — helmchart.yaml references it via existingClaim"
fi

# ─── Test 4: helmchart.yaml references the PVC via existingClaim ─────────────

echo "      - checking helmchart.yaml references mariadb-data-pvc via existingClaim"

if [ ! -f "src/apps/mariadb/k8s/helmchart.yaml" ]; then
  fail "helmchart.yaml does not exist at src/apps/mariadb/k8s/helmchart.yaml"
fi

if ! grep -q "existingClaim: mariadb-data-pvc" "src/apps/mariadb/k8s/helmchart.yaml"; then
  fail "helmchart.yaml does not reference 'existingClaim: mariadb-data-pvc' — Helm migration must reuse the pre-existing PVC to preserve data"
fi

# ─── Test 5: storage.yaml defines a PersistentVolume ────────────────────────

echo "      - checking mariadb storage manifest defines a PersistentVolume"

if ! echo "$storage_content" | grep -q "kind: PersistentVolume"; then
  fail "MariaDB storage manifest does not define a PersistentVolume resource"
fi

# ─── Test 6: PV uses app.kubernetes.io/name: mariadb label ──────────────────

echo "      - checking PV uses app.kubernetes.io/name: mariadb label"

if ! echo "$storage_content" | grep -q "app.kubernetes.io/name: mariadb"; then
  fail "MariaDB PV must carry 'app.kubernetes.io/name: mariadb' label for consistent label selectors"
fi

# ─── Test 7: PVC uses ReadWriteOnce access mode ──────────────────────────────

echo "      - checking PVC uses ReadWriteOnce access mode"

if ! echo "$storage_content" | grep -q "ReadWriteOnce"; then
  fail "MariaDB PVC must use ReadWriteOnce access mode — single-node StatefulSet storage"
fi

echo "    - mariadb storage configuration is valid"
