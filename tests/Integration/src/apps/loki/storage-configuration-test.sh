#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "LOKI STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating loki storage configuration"

STORAGE_MANIFEST="src/apps/loki/k8s/storage.yaml"
HELMCHART_MANIFEST="src/apps/loki/k8s/helmchart.yaml"

# ============================================================================
# Test 1: storage.yaml exists
# ============================================================================
echo "      - checking storage.yaml manifest exists"
if [ ! -f "$STORAGE_MANIFEST" ]; then
  fail "Loki storage manifest not found: $STORAGE_MANIFEST"
fi

# ============================================================================
# Test 2: PersistentVolume is defined in storage.yaml
# ============================================================================
echo "      - checking PersistentVolume is defined in storage.yaml"
if ! grep -Eq 'kind:[[:space:]]*PersistentVolume([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "storage.yaml must define a PersistentVolume"
fi

if ! grep -Eq 'name:[[:space:]]*loki-data-pv([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PersistentVolume must be named 'loki-data-pv'"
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

if ! grep -Eq 'name:[[:space:]]*loki-data-pvc([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PersistentVolumeClaim must be named 'loki-data-pvc'"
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

echo "      - checking PV hostPath is under storage/databases/loki"
if ! grep -q 'storage/databases/loki' "$STORAGE_MANIFEST"; then
  fail "PV hostPath must point to storage/databases/loki under the project root — consistent with Valkey/MariaDB/Authentik convention"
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
# Test 6: PV labels include app.kubernetes.io/name: loki and type: local
# ============================================================================
echo "      - checking PV label app.kubernetes.io/name: loki"
if ! grep -Eq 'app\.kubernetes\.io/name:[[:space:]]*loki([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV must have label app.kubernetes.io/name: loki"
fi

echo "      - checking PV label type: local"
if ! grep -Eq 'type:[[:space:]]*local([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV must have label type: local — project convention for hostPath PVs"
fi

# ============================================================================
# Test 7: PVC label includes app.kubernetes.io/name: loki
# ============================================================================
echo "      - checking PVC label app.kubernetes.io/name: loki"
# The label must appear at least twice (once in PV, once in PVC)
loki_label_count=$(grep -Ec 'app\.kubernetes\.io/name:[[:space:]]*loki([[:space:]]|$)' "$STORAGE_MANIFEST" || true)
if [ "$loki_label_count" -lt 2 ]; then
  fail "Both PV and PVC must have label app.kubernetes.io/name: loki (found only $loki_label_count occurrence(s))"
fi

# ============================================================================
# Test 8: PV and PVC accessModes include ReadWriteOnce
# ============================================================================
echo "      - checking PV and PVC accessModes include ReadWriteOnce"
if ! grep -Eq -- '- ReadWriteOnce([[:space:]]|$)' "$STORAGE_MANIFEST"; then
  fail "PV and PVC must set accessModes: [ReadWriteOnce]"
fi

# Verify ReadWriteOnce appears at least twice (once for PV, once for PVC)
rwonce_count=$(grep -Ec -- '- ReadWriteOnce([[:space:]]|$)' "$STORAGE_MANIFEST" || true)
if [ "$rwonce_count" -lt 2 ]; then
  fail "Both PV and PVC must set accessModes: [ReadWriteOnce] (found only $rwonce_count occurrence(s))"
fi

# ============================================================================
# Test 9: HelmChart CRD references the PVC (existingClaim: loki-data-pvc)
# ============================================================================
echo "      - checking HelmChart CRD references loki-data-pvc via existingClaim"
if [ ! -f "$HELMCHART_MANIFEST" ]; then
  fail "Loki HelmChart CRD not found: $HELMCHART_MANIFEST — cannot verify PVC reference"
fi

if ! grep -Eq 'existingClaim:[[:space:]]*loki-data-pvc([[:space:]]|$)' "$HELMCHART_MANIFEST"; then
  fail "HelmChart CRD must reference PVC 'loki-data-pvc' via existingClaim — the Helm migration must reuse the existing PVC to preserve stored log data"
fi

echo "    - loki storage configuration is valid"
