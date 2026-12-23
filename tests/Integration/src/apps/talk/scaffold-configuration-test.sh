#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TALK SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the talk module layout"

ROOT="src/apps/talk"

[ -f "$ROOT/README.md" ] || fail "missing $ROOT/README.md"
for manifest in workload.yaml ingress.yaml network-policy.yaml; do
  [ -f "$ROOT/k8s/$manifest" ] || fail "missing $ROOT/k8s/$manifest"
done
for script in set-secrets.sh set-config.sh bootstrap.sh; do
  [ -x "$ROOT/scripts/$script" ] || fail "$ROOT/scripts/$script must be executable"
done
[ -f "$ROOT/config/janus.jcfg" ] || fail "missing $ROOT/config/janus.jcfg"

echo "      - checking the workloads are hand-written, because no chart exists"
if compgen -G "$ROOT/k8s/helmchart*.yaml" >/dev/null; then
  fail "the talk high-performance backend has no upstream chart, so the module carries raw manifests"
fi
grep -Fq 'kind: Deployment' "$ROOT/k8s/workload.yaml" || fail "the workload is a Deployment"
grep -Fq 'kind: Service' "$ROOT/k8s/workload.yaml" || fail "the workload carries its Services"

echo "      - checking the images are the vendors', not built here"
[ ! -e "$ROOT/Dockerfile" ] || fail "the talk backend and TURN images are the vendors', not ours"
[ ! -e "$ROOT/scripts/build-image.sh" ] || fail "nothing here builds the talk service images"

echo "      - checking the module ships no compose-era placeholders"
for dir in tofu migration; do
  [ ! -e "$ROOT/$dir" ] || fail "$dir is a compose-era placeholder nothing reads"
done

echo "      - checking the bootstrap waits for both services"
for deployment in talk talk-turn; do
  grep -Fq "wait_for_workload \"\$TALOS_CLOUD_NAMESPACE\" deployment ${deployment}" "$ROOT/scripts/bootstrap.sh" ||
    fail "the bootstrap must wait for the ${deployment} deployment to appear"
  grep -Fq "rollout status deployment/${deployment}" "$ROOT/scripts/bootstrap.sh" ||
    fail "the bootstrap must wait for the ${deployment} deployment to be ready"
done

echo "    - talk module layout is valid"
