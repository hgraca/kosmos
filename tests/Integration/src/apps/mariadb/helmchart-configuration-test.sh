#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MARIADB HELMCHART CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mariadb helmchart.yaml configuration"

HELMCHART_PATH="src/apps/mariadb/k8s/helmchart.yaml"
OLD_MANIFEST_PATH="src/apps/mariadb/k8s/mariadb.yaml"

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

# ─── Test 7: file contains metadata.namespace: kube-system ──────────────────

echo "      - checking file contains metadata.namespace: kube-system"

if ! grep -Fq 'namespace: kube-system' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'namespace: kube-system' — k3s HelmController only watches kube-system for HelmChart CRDs"
fi

# ─── Test 8: file contains fullnameOverride: mariadb ────────────────────────

echo "      - checking file contains fullnameOverride: mariadb"

if ! grep -Fq 'fullnameOverride: mariadb' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'fullnameOverride: mariadb' — required to preserve predictable Service DNS name other apps depend on"
fi

# ─── Test 9: file contains official mariadb image (not bitnami/mariadb) ─────

echo "      - checking file contains official mariadb image reference (not bitnami/mariadb)"

if ! grep -Eq 'repository:[[:space:]]*mariadb([[:space:]]|$)' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'repository: mariadb' — must use the official mariadb image, not bitnami/mariadb"
fi

if grep -Eq 'repository:[[:space:]]*bitnami/mariadb' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'repository: bitnami/mariadb' — the official mariadb image must be used, not the Bitnami variant"
fi

# ─── Test 10: file contains resource limits (cpu, memory, limits) ────────────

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

# ─── Test 11: file contains existingClaim: mariadb-data-pvc ──────────────────

echo "      - checking file contains existingClaim: mariadb-data-pvc"

if ! grep -Fq 'existingClaim: mariadb-data-pvc' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'existingClaim: mariadb-data-pvc' — must reuse the pre-existing PVC to preserve data during Helm migration"
fi

# ─── Test 12: file references mariadb-root-credentials secret ───────────────

echo "      - checking file references mariadb-root-credentials secret"

if ! grep -Fq 'mariadb-root-credentials' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'mariadb-root-credentials' secret reference — root credentials must be injected via secretKeyRef"
fi

# ─── Test 13: file references wordpress-db-credentials secret ───────────────

echo "      - checking file references wordpress-db-credentials secret"

if ! grep -Fq 'wordpress-db-credentials' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'wordpress-db-credentials' secret reference — WordPress database credentials must be injected via secretKeyRef"
fi

# ─── Test 14: file contains MARIADB_ROOT_PASSWORD env var name ───────────────

echo "      - checking file contains MARIADB_ROOT_PASSWORD env var name"

if ! grep -Fq 'MARIADB_ROOT_PASSWORD' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'MARIADB_ROOT_PASSWORD' — required env var for MariaDB root authentication"
fi

# ─── Test 15: file contains MARIADB_DATABASE env var name ────────────────────

echo "      - checking file contains MARIADB_DATABASE env var name"

if ! grep -Fq 'MARIADB_DATABASE' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'MARIADB_DATABASE' — required env var to create the WordPress database on first start"
fi

# ─── Test 16: file contains MARIADB_USER env var name ────────────────────────

echo "      - checking file contains MARIADB_USER env var name"

if ! grep -Fq 'MARIADB_USER' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'MARIADB_USER' — required env var for the WordPress database user"
fi

# ─── Test 17: file contains MARIADB_PASSWORD env var name ────────────────────

echo "      - checking file contains MARIADB_PASSWORD env var name"

if ! grep -Fq 'MARIADB_PASSWORD' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'MARIADB_PASSWORD' — required env var for the WordPress database user password"
fi

# ─── Test 18: file does NOT contain openbao-env ──────────────────────────────

echo "      - checking file does not contain openbao-env (vestigial, intentionally removed)"

if grep -Fq 'openbao-env' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'openbao-env' — this envFrom reference is vestigial for MariaDB and must NOT be included per PDR 2026-04-06"
fi

# ─── Test 19: old mariadb.yaml raw manifest has been removed ─────────────────

echo "      - checking old mariadb.yaml raw manifest has been removed"

if [ -f "$OLD_MANIFEST_PATH" ]; then
  fail "Old manifest $OLD_MANIFEST_PATH still exists — it must be removed after Helm migration (workload is now managed by $HELMCHART_PATH)"
fi

# ─── Test 20: file contains terminationGracePeriodSeconds ────────────────────

echo "      - checking file contains terminationGracePeriodSeconds"

if ! grep -Fq 'terminationGracePeriodSeconds' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'terminationGracePeriodSeconds' — required for graceful StatefulSet pod shutdown"
fi

# ─── Test 21: file contains architecture: standalone ─────────────────────────

echo "      - checking file contains architecture: standalone"

if ! grep -Fq 'architecture: standalone' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'architecture: standalone' — single-instance MariaDB required for this stack"
fi

# ─── Test 22: file contains health probe with mariadb-admin ping ─────────────

echo "      - checking file contains health probe using mariadb-admin ping"

if ! grep -Fq 'mariadb-admin' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'mariadb-admin' — health probes must use mariadb-admin ping to check database readiness"
fi

# ─── Test 23: file contains mountPath /var/lib/mysql (not /bitnami/mariadb) ──

echo "      - checking file contains mountPath: /var/lib/mysql (not /bitnami/mariadb)"

if ! grep -Fq '/var/lib/mysql' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain '/var/lib/mysql' data mount path — the official mariadb image uses /var/lib/mysql, not /bitnami/mariadb"
fi

if grep -Eq 'mountPath:[[:space:]]*/bitnami/mariadb' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'mountPath: /bitnami/mariadb' — must use '/var/lib/mysql' for the official mariadb image"
fi

# ─── Test 24: file contains docker-entrypoint.sh in command section ──────────

echo "      - checking file contains docker-entrypoint.sh command override"

if ! grep -Fq 'docker-entrypoint.sh' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'docker-entrypoint.sh' — the official image entrypoint must be used to preserve database initialization on fresh deployments"
fi

# ─── Test 25: file contains usePasswordFiles: false ──────────────────────────

echo "      - checking file contains usePasswordFiles: false"

if ! grep -Fq 'usePasswordFiles: false' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'usePasswordFiles: false' — required to prevent Bitnami chart from mounting credential volumes that conflict with extraEnvVars strategy"
fi

# ─── Test 26: auth section does not use invalid 'enabled' parameter ──────────

echo "      - checking auth section does not use invalid 'enabled' parameter"

if grep -Eq '^\s+auth:\s*$' <<<"$file_content" && grep -A1 -E '^\s+auth:\s*$' <<<"$file_content" | grep -Eq 'enabled:'; then
  fail "$HELMCHART_PATH contains 'auth.enabled' which is NOT a valid Bitnami MariaDB chart parameter — use 'auth.usePasswordFiles', 'auth.forcePassword', 'auth.database', and 'auth.username' instead"
fi

echo "    - mariadb helmchart.yaml configuration is valid"
