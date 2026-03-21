#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "WORDPRESS STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating wordpress storage configuration"

# Test 1: Verify WordPress storage manifest exists (new approach) or storage is defined in main manifest (current approach)
echo "      - checking for wordpress storage configuration"
if [ -f "src/apps/wordpress/k8s/storage.yaml" ]; then
  # New approach - separate storage manifest
  storage_content=$(cat src/apps/wordpress/k8s/storage.yaml)
  if ! echo "$storage_content" | grep -q "kind: PersistentVolumeClaim"; then
    fail "WordPress storage manifest does not define PersistentVolumeClaim"
  fi
else
  # Current approach - storage defined in main manifest
  if [ ! -f "src/apps/wordpress/k8s/wordpress.yaml" ]; then
    fail "WordPress manifest (src/apps/wordpress/k8s/wordpress.yaml) does not exist"
  fi
  # Check that storage is defined in the main manifest
  if ! grep -q "PersistentVolumeClaim" src/apps/wordpress/k8s/wordpress.yaml; then
    fail "WordPress manifest does not contain PersistentVolumeClaim"
  fi
fi

# Test 2: Verify WordPress workload references storage properly
echo "      - checking wordpress workload references storage"
if ! "${KUBECTL[@]}" get deployment wordpress -n kosmos -o yaml | grep -q "persistentVolumeClaim:"; then
  fail "WordPress Deployment does not reference PersistentVolumeClaim"
fi

echo "    - wordpress storage configuration is valid"