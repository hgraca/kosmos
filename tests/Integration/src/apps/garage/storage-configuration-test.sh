#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage storage configuration"

STORAGE_MANIFEST="src/apps/garage/k8s/storage.yaml"
GARAGE_MANIFEST="src/apps/garage/k8s/garage.yaml"

# ============================================================================
# Test 1: storage.yaml exists
# ============================================================================
echo "      - checking storage.yaml manifest exists"
if [ ! -f "$STORAGE_MANIFEST" ]; then
  fail "Garage storage manifest not found: $STORAGE_MANIFEST"
fi

# ============================================================================
# Test 2: PersistentVolume garage-meta-pv is defined
# ============================================================================
echo "      - checking PersistentVolume kind is defined in storage.yaml"
if ! grep -Eq 'kind:[[:space:]]*PersistentVolume([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define PersistentVolume resources"
fi

echo "      - checking PersistentVolume garage-meta-pv is defined"
if ! grep -Eq 'name:[[:space:]]*garage-meta-pv([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define PersistentVolume named 'garage-meta-pv' — for Garage metadata (SQLite DB)"
fi

# ============================================================================
# Test 3: PersistentVolume garage-data-pv is defined
# ============================================================================
echo "      - checking PersistentVolume garage-data-pv is defined"
if ! grep -Eq 'name:[[:space:]]*garage-data-pv([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define PersistentVolume named 'garage-data-pv' — for Garage object data storage"
fi

# ============================================================================
# Test 4: PV uses TALOS_CLOUD_PROJECT_ROOT pattern for hostPath
# ============================================================================
echo "      - checking PV hostPath uses TALOS_CLOUD_PROJECT_ROOT pattern"
if ! grep -Eq 'TALOS_CLOUD_PROJECT_ROOT' "$STORAGE_MANIFEST"; then
  fail "PV hostPath must use \${TALOS_CLOUD_PROJECT_ROOT} for the storage path — hardcoded absolute paths break portability"
fi

echo "      - checking PV hostPath is under storage/databases/garage/meta"
if ! grep -q 'storage/databases/garage/meta' "$STORAGE_MANIFEST"; then
  fail "garage-meta-pv hostPath must point to storage/databases/garage/meta under the project root"
fi

echo "      - checking PV hostPath is under storage/databases/garage/data"
if ! grep -q 'storage/databases/garage/data' "$STORAGE_MANIFEST"; then
  fail "garage-data-pv hostPath must point to storage/databases/garage/data under the project root"
fi

# ============================================================================
# Test 5: PV namespace: talos-cloud (project convention for all PVs)
# ============================================================================
echo "      - checking PVs have namespace: talos-cloud"
if ! grep -Eq 'namespace:[[:space:]]*\$\{TALOS_CLOUD_NAMESPACE\}' "$STORAGE_MANIFEST"; then
  fail "PersistentVolumes must have namespace: talos-cloud in metadata — project convention for all PVs"
fi

# ============================================================================
# Test 6: PV storageClassName is "manual"
# ============================================================================
echo "      - checking PV storageClassName is manual"
if ! grep -Eq 'storageClassName:[[:space:]]*manual([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV storageClassName must be 'manual' — this is the project convention for hostPath PVs"
fi

# ============================================================================
# Test 7: PV labels include app.kubernetes.io/name: garage and type: local
# ============================================================================
echo "      - checking PV label app.kubernetes.io/name: garage"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*garage([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV must have label app.kubernetes.io/name: garage"
fi

echo "      - checking PV label type: local"
if ! grep -Eq 'type:[[:space:]]*local([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV must have label type: local — project convention for hostPath PVs"
fi

# ============================================================================
# Test 8: PVC labels include app.kubernetes.io/name: garage
#         The label must appear at least 3 times (2 PVs + 1 PVC labels section,
#         or 2 PVs + 2 PVCs — accept >= 3 for both PVs and both PVCs being labeled)
# ============================================================================
echo "      - checking PVC label app.kubernetes.io/name: garage"
garage_label_count=$(grep -Ec 'app\.kubernetes\.io/name:[[:space:]]*garage([[:space:]]|$)' "$STORAGE_MANIFEST" || true)
if [ "$garage_label_count" -lt 3 ]; then
  fail "PVs and PVCs must all have label app.kubernetes.io/name: garage (found only $garage_label_count occurrence(s), expected at least 3)"
fi

# ============================================================================
# Test 9: PV and PVC accessModes include ReadWriteOnce (at least 4 — 2 PVs + 2 PVCs)
# ============================================================================
echo "      - checking PV and PVC accessModes include ReadWriteOnce"
if ! grep -Eq -- '- ReadWriteOnce([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV and PVC must set accessModes: [ReadWriteOnce]"
fi

rwonce_count=$(grep -Ec -- '- ReadWriteOnce([[:space:]]|$)' "$STORAGE_MANIFEST" || true)
if [ "$rwonce_count" -lt 4 ]; then
  fail "Both PVs and both PVCs must set accessModes: [ReadWriteOnce] — expected 4 occurrences (2 PVs + 2 PVCs), found only $rwonce_count"
fi

# ============================================================================
# Test 10: PVC names garage-meta-pvc and garage-data-pvc are defined
# ============================================================================
echo "      - checking PersistentVolumeClaim kind is defined in storage.yaml"
if ! grep -Eq 'kind:[[:space:]]*PersistentVolumeClaim([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define PersistentVolumeClaim resources"
fi

echo "      - checking PVC garage-meta-pvc is defined"
if ! grep -Eq 'name:[[:space:]]*garage-meta-pvc([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define PersistentVolumeClaim named 'garage-meta-pvc' — binds to garage-meta-pv"
fi

echo "      - checking PVC garage-data-pvc is defined"
if ! grep -Eq 'name:[[:space:]]*garage-data-pvc([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define PersistentVolumeClaim named 'garage-data-pvc' — binds to garage-data-pv"
fi

# ============================================================================
# Test 11: PVC requests.storage values (1Gi for meta, 10Gi for data)
# ============================================================================
echo "      - checking PVC meta storage request is 1Gi"
if ! grep -Eq 'storage:[[:space:]]*1Gi([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "garage-meta-pvc must request storage: 1Gi — metadata (SQLite) is small"
fi

echo "      - checking PVC data storage request is 10Gi"
if ! grep -Eq 'storage:[[:space:]]*10Gi([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "garage-data-pvc must request storage: 10Gi — object data storage needs room to grow"
fi

# ============================================================================
# Test 12: StatefulSet manifest references both PVCs via claimName
# ============================================================================
echo "      - checking StatefulSet references garage-meta-pvc via claimName"
if [ ! -f "$GARAGE_MANIFEST" ]; then
  fail "Garage manifest not found: $GARAGE_MANIFEST — cannot verify PVC references"
fi

if ! grep -Eq 'claimName:[[:space:]]*garage-meta-pvc([[:space:]]|$)' "$GARAGE_MANIFEST"; then
  fail "StatefulSet must reference PVC 'garage-meta-pvc' via claimName — metadata volume mount"
fi

echo "      - checking StatefulSet references garage-data-pvc via claimName"
if ! grep -Eq 'claimName:[[:space:]]*garage-data-pvc([[:space:]]|$)' "$GARAGE_MANIFEST"; then
  fail "StatefulSet must reference PVC 'garage-data-pvc' via claimName — data volume mount"
fi

echo "    - garage storage configuration is valid"
