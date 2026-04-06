#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GRAFANA HELMCHART CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating grafana helmchart.yaml configuration"

HELMCHART_PATH="src/apps/grafana/k8s/helmchart.yaml"
OLD_MANIFEST_PATH="src/apps/grafana/k8s/grafana.yaml"

# ─── Test 1: helmchart.yaml exists ──────────────────────────────────────────

echo "      - checking helmchart.yaml exists"

if [ ! -f "$HELMCHART_PATH" ]; then
  fail "File does not exist at $HELMCHART_PATH"
fi

file_content="$(cat "$HELMCHART_PATH")"

# ─── Test 2: file contains apiVersion: helm.cattle.io/v1 ────────────────────

echo "      - checking file contains apiVersion: helm.cattle.io/v1"

if ! grep -Fq 'apiVersion: helm.cattle.io/v1' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'apiVersion: helm.cattle.io/v1'"
fi

# ─── Test 3: file contains kind: HelmChart ───────────────────────────────────

echo "      - checking file contains kind: HelmChart"

if ! grep -Fq 'kind: HelmChart' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'kind: HelmChart'"
fi

# ─── Test 4: file contains pinned chart URL with .tgz extension ─────────────

echo "      - checking file contains a pinned chart URL with .tgz extension"

if ! grep -Eq 'chart:.*\.tgz' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain a chart URL ending in .tgz — chart version must be pinned via a direct .tgz URL"
fi

# ─── Test 5: file does NOT contain oci:// ────────────────────────────────────

echo "      - checking file does not use oci:// protocol"

if grep -Fq 'oci://' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'oci://' — k3s HelmController does not support OCI references, use a direct .tgz HTTPS URL"
fi

# ─── Test 6: file contains targetNamespace: kosmos ──────────────────────────

echo "      - checking file contains targetNamespace: kosmos"

if ! grep -Fq 'targetNamespace: kosmos' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'targetNamespace: kosmos' — chart resources must deploy to the kosmos namespace"
fi

# ─── Test 7: file contains metadata.namespace: kube-system ─────────────────

echo "      - checking file contains metadata.namespace: kube-system"

if ! grep -Fq 'namespace: kube-system' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'namespace: kube-system' — k3s HelmController only watches kube-system namespace for HelmChart CRDs"
fi

# ─── Test 8: file contains fullnameOverride: grafana ────────────────────────

echo "      - checking file contains fullnameOverride: grafana"

if ! grep -Fq 'fullnameOverride: grafana' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'fullnameOverride: grafana' — required to preserve predictable resource names for NetworkPolicy label selectors and Service DNS"
fi

# ─── Test 9: file contains grafana/grafana image reference ──────────────────

echo "      - checking file contains grafana/grafana image reference"

if ! grep -Fq 'grafana/grafana' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'grafana/grafana' image reference — grafana/grafana-oss is deprecated from v12.4.0"
fi

# ─── Test 10: file contains resource limits (cpu, memory, limits) ───────────

echo "      - checking file contains resource limits (cpu and memory)"

if ! grep -Fq 'cpu' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'cpu' resource configuration"
fi

if ! grep -Fq 'memory' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'memory' resource configuration"
fi

if ! grep -Fq 'limits' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain resource 'limits' — both requests and limits are required"
fi

# ─── Test 11: file contains readOnlyRootFilesystem: true ────────────────────

echo "      - checking file contains readOnlyRootFilesystem: true"

if ! grep -Fq 'readOnlyRootFilesystem: true' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'readOnlyRootFilesystem: true' — security hardening required"
fi

# ─── Test 12: file contains capabilities drop: ALL ──────────────────────────

echo "      - checking file contains capabilities drop: ALL"

if ! grep -Fq 'capabilities' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'capabilities' security context"
fi

if ! grep -Fq 'drop' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'drop' under capabilities"
fi

if ! grep -Fq 'ALL' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'ALL' in capabilities drop list — all capabilities must be dropped"
fi

# ─── Test 13: file contains runAsNonRoot: true ───────────────────────────────

echo "      - checking file contains runAsNonRoot: true"

if ! grep -Fq 'runAsNonRoot: true' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'runAsNonRoot: true' — Grafana must run as a non-root user"
fi

# ─── Test 14: file contains runAsUser: 472 ───────────────────────────────────

echo "      - checking file contains runAsUser: 472"

if ! grep -Fq 'runAsUser: 472' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'runAsUser: 472' — Grafana's default non-root user UID"
fi

# ─── Test 15: file contains existingClaim: grafana-data-pvc ─────────────────

echo "      - checking file contains existingClaim: grafana-data-pvc"

if ! grep -Fq 'existingClaim: grafana-data-pvc' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'existingClaim: grafana-data-pvc' — Helm migration must reference the pre-existing PVC to preserve stored data"
fi

# ─── Test 16: file contains admin credentials secret reference ───────────────

echo "      - checking file contains admin credentials secret reference grafana-admin-credentials"

if ! grep -Fq 'grafana-admin-credentials' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'grafana-admin-credentials' — admin credentials must be sourced from the K8s Secret, not hardcoded"
fi

# ─── Test 17: file contains GF_SERVER_ROOT_URL configuration ─────────────────

echo "      - checking file contains GF_SERVER_ROOT_URL configuration"

if ! grep -Fq 'GF_SERVER_ROOT_URL' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'GF_SERVER_ROOT_URL' — required for correct redirect URLs and future OIDC readiness"
fi

# ─── Test 18: file contains Loki datasource (http://loki:3100) ───────────────

echo "      - checking file contains Loki datasource url http://loki:3100"

if ! grep -Fq 'http://loki:3100' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'http://loki:3100' — Grafana must be provisioned with a Loki datasource using the internal service DNS name"
fi

# ─── Test 19: file contains Recreate deployment strategy ─────────────────────

echo "      - checking file contains Recreate deployment strategy"

if ! grep -Fq 'Recreate' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'Recreate' deployment strategy — required for ReadWriteOnce PVC safety to prevent dual-attach during rollouts"
fi

# ─── Test 20: old grafana.yaml raw manifest has been removed ─────────────────

echo "      - checking old grafana.yaml raw manifest has been removed"

if [ -f "$OLD_MANIFEST_PATH" ]; then
  fail "Old manifest $OLD_MANIFEST_PATH still exists — it must be removed after Helm migration (workload is now managed by $HELMCHART_PATH)"
fi

# ─── Test 21: file contains terminationGracePeriodSeconds ────────────────────

echo "      - checking file contains terminationGracePeriodSeconds"

if ! grep -Fq 'terminationGracePeriodSeconds' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'terminationGracePeriodSeconds' — Grafana must be given time to flush pending writes before termination (project convention)"
fi

# ─── Test 22: file contains ingress disabled (enabled: false) ────────────────

echo "      - checking file contains ingress disabled (enabled: false)"

if ! grep -Fq 'enabled: false' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'enabled: false' for ingress — the Helm chart's built-in ingress must be disabled in favour of the standalone ingress.yaml"
fi

# ─── Test 23: file contains initChownData or init container for fix-permissions

echo "      - checking file contains initChownData or init container for fix-permissions"

if ! grep -Fq 'initChownData' <<<"$file_content" && ! grep -Fq 'fix-permissions' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'initChownData' or 'fix-permissions' — a chown init container is required so the non-root Grafana user (UID 472) can write to the pre-existing PVC"
fi

echo "    - grafana helmchart.yaml configuration is valid"
