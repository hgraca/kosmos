#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "OPENBAO HELMCHART CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating openbao helmchart.yaml configuration"

HELMCHART_PATH="src/apps/openbao/k8s/helmchart.yaml"
OLD_MANIFEST_PATH="src/apps/openbao/k8s/openbao.yaml"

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

# ─── Test 6: file does NOT contain 'latest' in chart URL ────────────────────

echo "      - checking file does not use 'latest' in chart URL"

if grep -Eq 'chart:.*latest' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'latest' in the chart URL — chart version must be pinned, no floating tags"
fi

# ─── Test 7: file contains targetNamespace: talos-cloud ──────────────────────────

echo "      - checking file contains targetNamespace: talos-cloud"

if ! grep -Fq 'targetNamespace: talos-cloud' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'targetNamespace: talos-cloud' — chart resources must deploy to the talos-cloud namespace"
fi

# ─── Test 8: file contains openbao/openbao image reference ──────────────────

echo "      - checking file contains openbao/openbao image reference"

if ! grep -Fq 'openbao/openbao' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'openbao/openbao' image reference"
fi

# ─── Test 9: file contains v2.5.1 image tag ─────────────────────────────────

echo "      - checking file contains v2.5.1 image tag"

if ! grep -Fq 'v2.5.1' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain image tag 'v2.5.1' — image version must be pinned"
fi

# ─── Test 10: file contains resource limits (cpu and memory) ─────────────────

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

# ─── Test 11: file contains allowPrivilegeEscalation: false ─────────────────

echo "      - checking file contains allowPrivilegeEscalation: false"

if ! grep -Fq 'allowPrivilegeEscalation: false' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'allowPrivilegeEscalation: false' — security hardening required"
fi

# ─── Test 12: file contains capabilities with drop and ALL ──────────────────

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

# ─── Test 13: file contains dataStorage with enabled: false ─────────────────

echo "      - checking file contains dataStorage with enabled: false"

if ! grep -Fq 'dataStorage' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'dataStorage' — chart's built-in PVC creation must be explicitly disabled"
fi

# Extract the dataStorage block to verify enabled: false
# The dataStorage section must have enabled: false (not enabled: true)
dataStorage_section="$(awk '/dataStorage:/{found=1} found{print; if(/enabled:/) exit}' <<<"$file_content")"
if ! grep -Fq 'enabled: false' <<<"$dataStorage_section"; then
  fail "$HELMCHART_PATH does not contain 'enabled: false' under dataStorage — chart-managed PVC creation must be disabled in favour of the existing openbao-data-pvc"
fi

# ─── Test 14: file contains claimName: openbao-data-pvc ─────────────────────

echo "      - checking file contains claimName: openbao-data-pvc"

if ! grep -Fq 'claimName: openbao-data-pvc' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'claimName: openbao-data-pvc' — existing PVC must be referenced via server.volumes"
fi

# ─── Test 15: file contains injector with enabled: false ────────────────────

echo "      - checking file contains injector with enabled: false"

if ! grep -Fq 'injector' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'injector' — unused chart component must be explicitly disabled"
fi

# Extract the injector block to verify enabled: false
injector_section="$(awk '/^[[:space:]]*injector:/{found=1} found{print; if(/enabled:/) exit}' <<<"$file_content")"
if ! grep -Fq 'enabled: false' <<<"$injector_section"; then
  fail "$HELMCHART_PATH does not contain 'enabled: false' under injector — the injector component must be explicitly disabled"
fi

# ─── Test 16: file contains health probe path /v1/sys/health ────────────────

echo "      - checking file contains health probe path /v1/sys/health"

if ! grep -Fq '/v1/sys/health' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain health probe path '/v1/sys/health' — readiness and liveness probes must be configured on the correct endpoint"
fi

# ─── Test 17: file does NOT contain openbao-env ─────────────────────────────

echo "      - checking file does NOT contain openbao-env (vestigial envFrom removed per PDR 2026-04-06)"

if grep -Fq 'openbao-env' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'openbao-env' — this envFrom reference is vestigial for OpenBao and must NOT be included per PDR 2026-04-06"
fi

# ─── Test 18: file contains fullnameOverride: openbao ───────────────────────

echo "      - checking file contains fullnameOverride: openbao"

if ! grep -Fq 'fullnameOverride: openbao' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'fullnameOverride: openbao' — this is required to preserve the 'openbao' Service DNS name that other apps depend on"
fi

# ─── Test 19: old openbao.yaml raw manifest has been removed ────────────────

echo "      - checking old openbao.yaml raw manifest has been removed"

if [ -f "$OLD_MANIFEST_PATH" ]; then
  fail "Old manifest $OLD_MANIFEST_PATH still exists — it must be removed after Helm migration (workload is now managed by $HELMCHART_PATH)"
fi

echo "    - openbao helmchart.yaml configuration is valid"
