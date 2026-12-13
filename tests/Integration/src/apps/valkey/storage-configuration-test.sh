#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VALKEY STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating valkey storage configuration"

if [ ! -f "src/apps/valkey/k8s/storage.yaml" ]; then
  fail "Valkey storage manifest (src/apps/valkey/k8s/storage.yaml) does not exist"
fi

storage_content=$(cat src/apps/valkey/k8s/storage.yaml)

echo "      - checking the manifest defines a PersistentVolume and a claim"
echo "$storage_content" | grep -q "kind: PersistentVolumeClaim" ||
  fail "Valkey storage manifest does not define a PersistentVolumeClaim"
echo "$storage_content" | grep -q "kind: PersistentVolume" ||
  fail "Valkey storage manifest does not define a PersistentVolume"
echo "$storage_content" | grep -q "name: valkey-data-pvc" ||
  fail "the claim must be named valkey-data-pvc"
echo "$storage_content" | grep -q "app.kubernetes.io/name: valkey" ||
  fail "the volume must carry the app label"
echo "$storage_content" | grep -q "ReadWriteOnce" ||
  fail "a single-node server takes ReadWriteOnce"

echo "      - checking the workload is the only consumer of the claim"
grep -q "claimName: valkey-data-pvc" "src/apps/valkey/k8s/valkey.yaml" ||
  fail "valkey.yaml must take the claim"
if grep -rq "existingClaim: valkey-data-pvc" src/apps/valkey/k8s; then
  fail "no chart remains to reference the claim as existingClaim"
fi

echo "      - checking the data directory survives the pod"
grep -q "mountPath: /data" "src/apps/valkey/k8s/valkey.yaml" ||
  fail "the claim must be mounted at /data, the image's own data directory"

echo "    - valkey storage configuration is valid"
