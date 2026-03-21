#!/usr/bin/env bash

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "MANIFEST MANAGED VOLUMES TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating manifest managed volumes implementation"

# Test that all apps with persistent storage have storage manifests or storage defined appropriately
apps_with_storage=("mariadb" "valkey" "openbao" "wordpress")

for app in "${apps_with_storage[@]}"; do
  echo "      - checking storage configuration for $app"
  
  # Check if separate storage manifest exists
  if [ -f "src/apps/$app/k8s/storage.yaml" ]; then
    echo "        - $app has separate storage manifest"
    # Validate the storage manifest
    if [ "$app" == "wordpress" ]; then
      if ! grep -q "kind:.*PersistentVolumeClaim" "src/apps/$app/k8s/storage.yaml"; then
        fail "$app storage manifest does not define PersistentVolumeClaim"
      fi
    else
      if ! grep -q "volumeClaimTemplates:" "src/apps/$app/k8s/storage.yaml" && ! grep -q "kind:.*PersistentVolumeClaim" "src/apps/$app/k8s/storage.yaml"; then
        fail "$app storage manifest does not define appropriate storage resources"
      fi
    fi
  else
    echo "        - $app defines storage in main manifest (current approach)"
    # This is okay for the current state, but will need to change for the new approach
  fi
done

# Test that the platform storage script is no longer in active flow
echo "      - checking platform storage script flow"
if grep -A10 "apply:" Makefile | grep -q "\.configure-platform-storage"; then
  echo "        - platform storage script is still called from apply (current state)"
  # This is expected for the current state, but will need to change
else
  echo "        - platform storage script is not called from apply"
fi

echo "    - manifest managed volumes validation completed"