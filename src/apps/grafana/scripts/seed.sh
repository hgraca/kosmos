#!/usr/bin/env bash
# Grafana seed script.
#
# Ensures the Grafana admin password matches the grafana-admin-credentials secret.
# This is necessary because Grafana only sets GF_SECURITY_ADMIN_PASSWORD on first
# startup — subsequent changes to the secret require an explicit password reset.
#
# Called from the host machine via: make apply → .apply-app-seed → .run-app-script

set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

fail() {
  echo "GRAFANA SEED FAILED: $1" >&2
  exit 1
}

if [ -z "${GRAFANA_ADMIN_PASSWORD:-}" ]; then
  fail "GRAFANA_ADMIN_PASSWORD must be set in .env"
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status deployment/grafana --timeout=120s >/dev/null

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" exec deployment/grafana -- \
  grafana cli admin reset-admin-password "${GRAFANA_ADMIN_PASSWORD}" >/dev/null 2>&1

echo "GRAFANA_SEED_STATUS=OK"
