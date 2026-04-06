#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "LOKI HELMCHART CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating loki helmchart.yaml configuration"

HELMCHART_PATH="src/apps/loki/k8s/helmchart.yaml"
OLD_MANIFEST_PATH="src/apps/loki/k8s/loki.yaml"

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

# ─── Test 8: file contains fullnameOverride: loki ────────────────────────────

echo "      - checking file contains fullnameOverride: loki"

if ! grep -Fq 'fullnameOverride: loki' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'fullnameOverride: loki' — required to preserve predictable resource names for NetworkPolicy label selectors and Service DNS"
fi

# ─── Test 9: file contains deploymentMode: SingleBinary ─────────────────────

echo "      - checking file contains deploymentMode: SingleBinary"

if ! grep -Fq 'SingleBinary' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'SingleBinary' deploymentMode — Loki must run as SingleBinary for single-node k3s"
fi

# ─── Test 10: file contains grafana/loki image reference ────────────────────

echo "      - checking file contains grafana/loki image reference"

if ! grep -Fq 'grafana/loki' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'grafana/loki' image reference"
fi

# ─── Test 11: file contains auth_enabled: false ──────────────────────────────

echo "      - checking file contains auth_enabled: false"

if ! grep -Fq 'auth_enabled: false' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'auth_enabled: false' — single-tenant deployment requires auth disabled"
fi

# ─── Test 12: file contains resource limits (cpu, memory, limits) ───────────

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

# ─── Test 13: file contains readOnlyRootFilesystem: true ────────────────────

echo "      - checking file contains readOnlyRootFilesystem: true"

if ! grep -Fq 'readOnlyRootFilesystem: true' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'readOnlyRootFilesystem: true' — security hardening required"
fi

# ─── Test 14: file contains capabilities drop: ALL ──────────────────────────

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

# ─── Test 15: file contains runAsNonRoot: true ───────────────────────────────

echo "      - checking file contains runAsNonRoot: true"

if ! grep -Fq 'runAsNonRoot: true' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'runAsNonRoot: true' — Loki must run as a non-root user"
fi

# ─── Test 16: file contains runAsUser: 10001 ─────────────────────────────────

echo "      - checking file contains runAsUser: 10001"

if ! grep -Fq 'runAsUser: 10001' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'runAsUser: 10001' — Loki's default non-root user UID"
fi

# ─── Test 17: file contains retention_period setting ────────────────────────

echo "      - checking file contains retention_period setting"

if ! grep -Fq 'retention_period' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'retention_period' — log data must not accumulate indefinitely"
fi

# ─── Test 18: file contains store: tsdb (TSDB index) ────────────────────────

echo "      - checking file contains store: tsdb (TSDB index)"

if ! grep -Fq 'tsdb' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'tsdb' — schema_config must use TSDB as the recommended index store for Loki v13 schema"
fi

# ─── Test 19: file contains pattern_ingester configuration ──────────────────

echo "      - checking file contains pattern_ingester configuration"

if ! grep -Fq 'pattern_ingester' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'pattern_ingester' — must be explicitly configured to avoid spurious Loki 3.x startup warnings"
fi

# ─── Test 20: file contains existingClaim: loki-data-pvc ────────────────────

echo "      - checking file contains existingClaim: loki-data-pvc"

if ! grep -Fq 'existingClaim: loki-data-pvc' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'existingClaim: loki-data-pvc' — Helm migration must reference the pre-existing PVC to preserve stored log data"
fi

# ─── Test 21: old loki.yaml raw manifest has been removed ───────────────────

echo "      - checking old loki.yaml raw manifest has been removed"

if [ -f "$OLD_MANIFEST_PATH" ]; then
  fail "Old manifest $OLD_MANIFEST_PATH still exists — it must be removed after Helm migration (workload is now managed by $HELMCHART_PATH)"
fi

# ─── Test 22: file contains terminationGracePeriodSeconds ───────────────────

echo "      - checking file contains terminationGracePeriodSeconds"

if ! grep -Fq 'terminationGracePeriodSeconds' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'terminationGracePeriodSeconds' — Loki must be given time to flush pending writes before termination (project convention)"
fi

# ─── Test 23: livenessProbe is configured ────────────────────────────────────

echo "      - checking livenessProbe is configured"

if ! grep -Fq 'livenessProbe:' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'livenessProbe:' — liveness probe required so Kubernetes can restart a hung Loki process"
fi

# ─── Test 24: readinessProbe is configured ───────────────────────────────────

echo "      - checking readinessProbe is configured"

if ! grep -Fq 'readinessProbe:' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'readinessProbe:' — readiness probe required so Kubernetes withholds traffic until Loki is ready"
fi

echo "    - loki helmchart.yaml configuration is valid"
