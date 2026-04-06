#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VECTOR HELMCHART CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating vector helmchart.yaml configuration"

HELMCHART_PATH="src/apps/vector/k8s/helmchart.yaml"
OLD_MANIFEST_PATH="src/apps/vector/k8s/vector.yaml"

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

# ─── Test 7: file contains role: Agent (DaemonSet role) ─────────────────────

echo "      - checking file contains role: Agent (DaemonSet role)"

if ! grep -Fq 'role: Agent' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'role: Agent' — Vector must be deployed as a DaemonSet (Agent role) to collect logs from all nodes"
fi

# ─── Test 8: file contains timberio/vector image reference ──────────────────

echo "      - checking file contains timberio/vector image reference"

if ! grep -Fq 'timberio/vector' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'timberio/vector' image reference"
fi

# ─── Test 9: file contains resource limits (cpu and memory) ─────────────────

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

# ─── Test 10: file contains readOnlyRootFilesystem: true ────────────────────

echo "      - checking file contains readOnlyRootFilesystem: true"

if ! grep -Fq 'readOnlyRootFilesystem: true' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'readOnlyRootFilesystem: true' — security hardening required"
fi

# ─── Test 11: file contains capabilities with drop and ALL ──────────────────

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

# ─── Test 12: file contains tolerations with Exists operator ────────────────

echo "      - checking file contains tolerations with operator: Exists"

if ! grep -Fq 'tolerations' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'tolerations' — DaemonSet must tolerate all node taints to run on every node including control-plane"
fi

if ! grep -Fq 'Exists' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'Exists' operator in tolerations — operator: Exists schedules Vector on all nodes"
fi

# ─── Test 13: file contains kubernetes_logs source type ─────────────────────

echo "      - checking file contains kubernetes_logs source type"

if ! grep -Fq 'kubernetes_logs' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'kubernetes_logs' — Vector must be configured to collect Kubernetes container logs"
fi

# ─── Test 14: file contains Loki sink with http://loki:3100 ─────────────────

echo "      - checking file contains Loki sink endpoint http://loki:3100"

if ! grep -Fq 'http://loki:3100' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain Loki sink endpoint 'http://loki:3100' — Loki service DNS name within the kosmos namespace"
fi

# ─── Test 15: file contains fullnameOverride: vector ────────────────────────

echo "      - checking file contains fullnameOverride: vector"

if ! grep -Fq 'fullnameOverride: vector' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'fullnameOverride: vector' — required to preserve predictable resource names for NetworkPolicy label selectors"
fi

# ─── Test 16: file contains hostPath volumes (/var/log and /var/lib/rancher) ─

echo "      - checking file contains hostPath volume for /var/log"

if ! grep -Fq '/var/log' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain '/var/log' hostPath volume — required to read container log files from the host"
fi

echo "      - checking file contains hostPath volume for /var/lib/rancher"

if ! grep -Fq '/var/lib/rancher' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain '/var/lib/rancher' hostPath volume — required to read k3s/containerd log metadata"
fi

# ─── Test 17: old vector.yaml raw manifest has been removed ─────────────────

echo "      - checking old vector.yaml raw manifest has been removed"

if [ -f "$OLD_MANIFEST_PATH" ]; then
  fail "Old manifest $OLD_MANIFEST_PATH still exists — it must be removed after Helm migration (workload is now managed by $HELMCHART_PATH)"
fi

# ─── Test 18: file contains metadata.namespace: kube-system ─────────────────

echo "      - checking file contains metadata.namespace: kube-system"

if ! grep -Fq 'namespace: kube-system' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'namespace: kube-system' — k3s HelmController only watches kube-system namespace for HelmChart CRDs"
fi

# ─── Test 19: defaultVolumes overridden to empty array ──────────────────────

echo "      - checking defaultVolumes overridden to empty array"

if ! grep -Fq 'defaultVolumes: []' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'defaultVolumes: []' — chart built-in volumes must be cleared to avoid conflicts with explicit extraVolumes"
fi

# ─── Test 20: defaultVolumeMounts overridden to empty array ─────────────────

echo "      - checking defaultVolumeMounts overridden to empty array"

if ! grep -Fq 'defaultVolumeMounts: []' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'defaultVolumeMounts: []' — chart built-in volume mounts must be cleared to avoid conflicts with explicit extraVolumeMounts"
fi

# ─── Test 21: health probes configured with /health endpoint ────────────────

echo "      - checking livenessProbe is configured"

if ! grep -Fq 'livenessProbe:' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'livenessProbe:' — liveness probe required so Kubernetes can restart a hung Vector process"
fi

echo "      - checking readinessProbe is configured"

if ! grep -Fq 'readinessProbe:' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'readinessProbe:' — readiness probe required so Kubernetes withholds traffic until Vector is ready"
fi

echo "      - checking health probes use /health endpoint"

if ! grep -Fq 'path: /health' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'path: /health' — probes must target the Vector health endpoint"
fi

echo "      - checking health probes target port 8686"

if ! grep -Fq 'port: 8686' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'port: 8686' — probes must target Vector's health API port"
fi

echo "    - vector helmchart.yaml configuration is valid"
