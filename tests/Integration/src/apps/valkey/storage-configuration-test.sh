#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "VALKEY STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating valkey storage configuration"

# Test 1: Verify Valkey storage manifest exists (new approach) or storage is defined in main manifest (current approach)
echo "      - checking for valkey storage configuration"
if [ -f "src/apps/valkey/k8s/storage.yaml" ]; then
  # New approach - separate storage manifest
  storage_content=$(cat src/apps/valkey/k8s/storage.yaml)
  if ! echo "$storage_content" | grep -q "kind: PersistentVolumeClaim" && [[ ! "$storage_content" =~ "volumeClaimTemplates:" ]]; then
    fail "Valkey storage manifest does not define appropriate storage resources"
  fi
else
  # Current approach - storage defined in main manifest
  if [ ! -f "src/apps/valkey/k8s/valkey.yaml" ]; then
    fail "Valkey manifest (src/apps/valkey/k8s/valkey.yaml) does not exist"
  fi
  # Check that storage is defined in the main manifest
  if ! grep -q "volumeClaimTemplates:" src/apps/valkey/k8s/valkey.yaml; then
    fail "Valkey manifest does not contain volumeClaimTemplates"
  fi
fi

# Test 2: Verify Valkey workload references storage properly
echo "      - checking valkey workload references storage"
if ! "${KUBECTL[@]}" get statefulset valkey -n kosmos -o yaml | grep -q "volumeClaimTemplates:"; then
  # If not using volumeClaimTemplates, check for PVC references
  if ! "${KUBECTL[@]}" get statefulset valkey -n kosmos -o yaml | grep -q "persistentVolumeClaim:"; then
    fail "Valkey StatefulSet does not reference storage properly"
  fi
fi

echo "    - valkey storage configuration is valid"