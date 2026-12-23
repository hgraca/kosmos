#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WHITEBOARD SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the whiteboard module layout"

ROOT="src/apps/whiteboard"

[ -f "$ROOT/README.md" ] || fail "missing $ROOT/README.md"
for manifest in workload.yaml ingress.yaml network-policy.yaml; do
  [ -f "$ROOT/k8s/$manifest" ] || fail "missing $ROOT/k8s/$manifest"
done
for script in set-secrets.sh bootstrap.sh; do
  [ -x "$ROOT/scripts/$script" ] || fail "$ROOT/scripts/$script must be executable"
done

echo "      - checking the workload is hand-written, because no chart exists"
if compgen -G "$ROOT/k8s/helmchart*.yaml" >/dev/null; then
  fail "the whiteboard server has no upstream chart, so the module carries raw manifests"
fi
grep -Fq 'kind: Deployment' "$ROOT/k8s/workload.yaml" || fail "the workload is a Deployment"
grep -Fq 'kind: Service' "$ROOT/k8s/workload.yaml" || fail "the workload carries its Service"

echo "      - checking the image is the vendor's, not built here"
[ ! -e "$ROOT/Dockerfile" ] || fail "the whiteboard collaboration server image is the vendor's, not ours"
[ ! -e "$ROOT/scripts/build-image.sh" ] || fail "nothing here builds the whiteboard server image"

echo "      - checking the module ships no compose-era placeholders"
for dir in tofu migration; do
  [ ! -e "$ROOT/$dir" ] || fail "$dir is a compose-era placeholder nothing reads"
done

echo "      - checking the bootstrap waits for the collaboration server"
grep -Fq 'wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment whiteboard' "$ROOT/scripts/bootstrap.sh" ||
  fail "the bootstrap must wait for the whiteboard deployment to appear"
grep -Fq 'rollout status deployment/whiteboard' "$ROOT/scripts/bootstrap.sh" ||
  fail "the bootstrap must wait for the whiteboard deployment to be ready"

echo "    - whiteboard module layout is valid"
