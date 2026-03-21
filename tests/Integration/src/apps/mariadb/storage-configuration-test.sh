#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "MARIADB STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mariadb storage configuration"

# Test 1: Verify MariaDB storage manifest exists
echo "      - checking for mariadb storage manifest"
if [ ! -f "src/apps/mariadb/k8s/storage.yaml" ]; then
  fail "MariaDB storage manifest (src/apps/mariadb/k8s/storage.yaml) does not exist"
fi

# Test 2: Verify MariaDB workload references local storage
echo "      - checking mariadb workload references local storage"
if ! "${KUBECTL[@]}" get statefulset mariadb -n kosmos -o yaml | grep -q "volumeClaimTemplates:"; then
  # If not using volumeClaimTemplates, check for PVC references
  if ! "${KUBECTL[@]}" get statefulset mariadb -n kosmos -o yaml | grep -q "persistentVolumeClaim:"; then
    fail "MariaDB StatefulSet does not reference storage properly"
  fi
fi

# Test 3: Verify the storage manifest defines appropriate storage resources
echo "      - checking mariadb storage manifest content"
storage_content=$(cat src/apps/mariadb/k8s/storage.yaml)
if ! echo "$storage_content" | grep -q "kind: PersistentVolumeClaim" && [[ ! "$storage_content" =~ "volumeClaimTemplates:" ]]; then
  fail "MariaDB storage manifest does not define appropriate storage resources"
fi

echo "    - mariadb storage configuration is valid"