#!/usr/bin/env bash
# requires-cluster: checks the rollout Jobs and CronJob after a GitOps sync
# The manifest tests say what these hooks are meant to do; only a running
# cluster shows whether they ran and converged. Each assertion reads state that
# outlives the Job's TTL, so a cluster synced days ago still passes.

set -euo pipefail

fail() {
  echo "ROLLOUT RUNTIME TEST FAILED: $1" >&2
  exit 1
}

KUBECTL=(kubectl --kubeconfig ".kube/config")
NS=talos-cloud

echo "    - validating the rollout Jobs and CronJob in the running cluster"

echo "      - checking the keycloak bootstrap converged the deployment's theme hash"
want="$("${KUBECTL[@]}" -n "$NS" get configmap keycloak-theme -o json 2>/dev/null |
  jq -S -c '.data' | sha256sum | cut -c1-16)" || true
[ -n "$want" ] && [ "$want" != "e3b0c44298fc1c14" ] ||
  fail "could not hash the keycloak-theme ConfigMap"
got="$("${KUBECTL[@]}" -n "$NS" get deployment keycloak \
  -o jsonpath='{.spec.template.metadata.annotations.talos-cloud-theme-hash}' 2>/dev/null || true)"
[ "$got" = "$want" ] ||
  fail "the keycloak Deployment theme hash is '${got}', want '${want}' — the bootstrap Job did not converge it"
succeeded="$("${KUBECTL[@]}" -n "$NS" get job keycloak-bootstrap \
  -o jsonpath='{.status.succeeded}' 2>/dev/null || true)"
if [ -n "$succeeded" ] && [ "$succeeded" != "1" ]; then
  fail "the keycloak-bootstrap Job is present but succeeded='${succeeded}'"
fi

echo "      - checking the sites secret-roll converged the Portal Deployment"
want="$("${KUBECTL[@]}" -n "$NS" get secret sites-core-db -o json 2>/dev/null |
  jq -S -c '.data // {}' | sha256sum | cut -c1-16)" || true
[[ "$want" =~ ^[0-9a-f]{16}$ ]] || fail "could not read the sites-core-db Secret"
got="$("${KUBECTL[@]}" -n "$NS" get deployment sites \
  -o jsonpath='{.spec.template.metadata.annotations.talos-cloud-sites-core-db-hash}' 2>/dev/null || true)"
[ "$got" = "$want" ] ||
  fail "the sites Deployment carries '${got}', want '${want}' — the secret-roll Job did not converge it"

echo "      - waiting for the maps-routing graph-roll CronJob to complete a run"
last=""
for _ in $(seq 1 40); do
  last="$("${KUBECTL[@]}" -n "$NS" get cronjob maps-routing-graph-roll \
    -o jsonpath='{.status.lastSuccessfulTime}' 2>/dev/null || true)"
  [ -n "$last" ] && break
  sleep 3
done
[ -n "$last" ] ||
  fail "the maps-routing graph-roll CronJob has not completed a run within two minutes"

echo "    - the rollout Jobs and CronJob converged"
