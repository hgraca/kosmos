#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VECTOR STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating vector storage configuration"

STORAGE_MANIFEST="src/apps/vector/k8s/storage.yaml"
VECTOR_MANIFEST="src/apps/vector/k8s/vector.yaml"

# ============================================================================
# Test 1: storage.yaml exists
# ============================================================================
echo "      - checking storage.yaml manifest exists"
if [ ! -f "$STORAGE_MANIFEST" ]; then
  fail "Vector storage manifest not found: $STORAGE_MANIFEST"
fi

# ============================================================================
# Test 2: PersistentVolume is defined in storage.yaml
# ============================================================================
echo "      - checking PersistentVolume is defined in storage.yaml"
if ! grep -Eq 'kind:[[:space:]]*PersistentVolume([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define a PersistentVolume"
fi

if ! grep -Eq 'name:[[:space:]]*vector-data-pv([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PersistentVolume must be named 'vector-data-pv'"
fi

echo "      - checking PersistentVolume has namespace: kosmos"
if ! grep -Eq 'namespace:[[:space:]]*kosmos' "$STORAGE_MANIFEST"; then
  fail "PersistentVolume must have namespace: kosmos in metadata — this is the project convention for all PVs"
fi

# ============================================================================
# Test 3: PersistentVolumeClaim is defined in storage.yaml
# ============================================================================
echo "      - checking PersistentVolumeClaim is defined in storage.yaml"
if ! grep -Eq 'kind:[[:space:]]*PersistentVolumeClaim([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define a PersistentVolumeClaim"
fi

if ! grep -Eq 'name:[[:space:]]*vector-data-pvc([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PersistentVolumeClaim must be named 'vector-data-pvc'"
fi

# ============================================================================
# Test 4: PV uses KOSMOS_PROJECT_ROOT pattern for hostPath
#         This ensures the storage path is derived from the project root env var
#         rather than hardcoding an absolute path.
# ============================================================================
echo "      - checking PV hostPath uses KOSMOS_PROJECT_ROOT pattern"
if ! grep -Eq 'KOSMOS_PROJECT_ROOT' "$STORAGE_MANIFEST"; then
  fail "PV hostPath must use \${KOSMOS_PROJECT_ROOT} for the storage path — hardcoded absolute paths break portability"
fi

if ! grep -q 'storage/logs/vector' "$STORAGE_MANIFEST"; then
  fail "PV hostPath must point to storage/logs/vector under the project root"
fi

# ============================================================================
# Test 5: PV storageClassName is "manual"
#         All app PVs in this project use storageClassName: manual to match
#         their corresponding PVCs.
# ============================================================================
echo "      - checking PV storageClassName is manual"
if ! grep -Eq 'storageClassName:[[:space:]]*manual([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV storageClassName must be 'manual' — this is the project convention for hostPath PVs"
fi

# ============================================================================
# Test 6: DaemonSet references the PVC (vector-data-pvc)
#         The manifest must mount the PVC, not a raw hostPath, for the sink output.
# ============================================================================
echo "      - checking DaemonSet references vector-data-pvc"
if [ ! -f "$VECTOR_MANIFEST" ]; then
  fail "Vector manifest not found: $VECTOR_MANIFEST — cannot verify PVC reference"
fi

if ! grep -Eq 'claimName:[[:space:]]*vector-data-pvc([[:space:]]|$)' "$VECTOR_MANIFEST"; then
  fail "DaemonSet must reference PVC 'vector-data-pvc' via claimName — the file sink output uses PV/PVC, not a raw hostPath"
fi

echo "    - vector storage configuration is valid"
