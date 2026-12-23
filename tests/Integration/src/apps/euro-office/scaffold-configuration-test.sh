#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "EURO-OFFICE SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the euro-office module layout"

for dir in src/apps/euro-office/k8s src/apps/euro-office/scripts; do
  [ -d "$dir" ] || fail "missing $dir"
done

[ -f "src/apps/euro-office/README.md" ] || fail "missing src/apps/euro-office/README.md"
[ -x "src/apps/euro-office/scripts/set-secrets.sh" ] || fail "src/apps/euro-office/scripts/set-secrets.sh must be executable"

for manifest in workload.yaml ingress.yaml network-policy.yaml storage.yaml; do
  [ -f "src/apps/euro-office/k8s/$manifest" ] || fail "missing k8s/$manifest"
done

echo "      - checking the workload is hand-written, because no chart exists"
# Nothing upstream charts the document server; a HelmChart CR here would have to
# invent one, and the apply loop's `helmchart*.yaml` is applied untouched.
if compgen -G "src/apps/euro-office/k8s/helmchart*.yaml" >/dev/null; then
  fail "the document server has no upstream chart, so the module carries raw manifests"
fi
grep -Fq 'kind: Deployment' src/apps/euro-office/k8s/workload.yaml || fail "the workload is a Deployment"
grep -Fq 'kind: Service' src/apps/euro-office/k8s/workload.yaml || fail "the workload carries its Service"

echo "      - checking the hostPath PV derives its path from the apply loop's one placeholder"
grep -Fq '${TALOS_CLOUD_PROJECT_ROOT}' src/apps/euro-office/k8s/storage.yaml ||
  fail "the PV must use TALOS_CLOUD_PROJECT_ROOT, the only placeholder envsubst expands"

echo "      - checking the module ships no compose-era placeholders"
for dir in tofu migration; do
  [ ! -e "src/apps/euro-office/$dir" ] || fail "$dir is a compose-era placeholder nothing reads"
done

echo "      - checking the image is not built here"
# The vendors publish the image; the module only runs it. A Dockerfile would be
# a second thing to maintain and to pin.
[ ! -e "src/apps/euro-office/Dockerfile" ] || fail "the document server image is the vendor's, not ours"
[ ! -e "src/apps/euro-office/scripts/build-image.sh" ] ||
  fail "nothing here builds the document server image"

echo "    - euro-office module layout is valid"
