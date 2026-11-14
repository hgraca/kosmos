#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "OPENBAO STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating openbao storage configuration"

# Test 1: Verify OpenBao storage manifest exists (new approach) or storage is defined in main manifest (current approach)
echo "      - checking for openbao storage configuration"
if [ -f "src/apps/openbao/k8s/storage.yaml" ]; then
  # New approach - separate storage manifest
  storage_content=$(cat src/apps/openbao/k8s/storage.yaml)
  if ! echo "$storage_content" | grep -q "kind: PersistentVolumeClaim" && [[ ! "$storage_content" =~ "volumeClaimTemplates:" ]]; then
    fail "OpenBao storage manifest does not define appropriate storage resources"
  fi
else
  # Current approach - storage defined in main manifest
  if [ ! -f "src/apps/openbao/k8s/openbao.yaml" ]; then
    fail "OpenBao manifest (src/apps/openbao/k8s/openbao.yaml) does not exist"
  fi
  # Check that storage is defined in the main manifest
  if ! grep -q "volumeClaimTemplates:" src/apps/openbao/k8s/openbao.yaml; then
    fail "OpenBao manifest does not contain volumeClaimTemplates"
  fi
fi

# Test 2: Verify the chart values reference the storage claim. This is a
# manifest assertion: the app is disabled, so there is no live StatefulSet.
echo "      - checking the chart references the storage claim"
if ! grep -q "claimName: openbao-data-pvc" src/apps/openbao/k8s/helmchart.yaml; then
  fail "OpenBao chart values do not reference openbao-data-pvc"
fi

echo "    - openbao storage configuration is valid"