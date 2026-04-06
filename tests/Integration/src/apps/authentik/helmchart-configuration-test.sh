#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK HELMCHART CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik helmchart.yaml configuration"

HELMCHART_PATH="src/apps/authentik/k8s/helmchart.yaml"
OLD_MANIFEST_PATH="src/apps/authentik/k8s/authentik.yaml"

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

# ─── Test 8: file contains nameOverride (global.nameOverride or fullnameOverride) ───

echo "      - checking file contains nameOverride for predictable Service DNS"

if ! grep -Eq '(global\.nameOverride|fullnameOverride|nameOverride):' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'nameOverride' or 'fullnameOverride' — required to preserve predictable Service DNS name other apps depend on"
fi

# ─── Test 9: file contains ghcr.io/goauthentik/server image reference ───────

echo "      - checking file contains ghcr.io/goauthentik/server image reference"

if ! grep -Fq 'ghcr.io/goauthentik/server' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'ghcr.io/goauthentik/server' image reference — must use the official Authentik server image"
fi

# ─── Test 10: file contains image tag 2025.8.0 ───────────────────────────────

echo "      - checking file contains image tag 2025.8.0"

if ! grep -Fq '2025.8.0' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain image tag '2025.8.0' — image tag must be pinned to a specific version"
fi

# ─── Test 11: postgresql subchart is disabled (nested YAML, not dot-separated) ─

echo "      - checking postgresql subchart is disabled (enabled: false)"

if ! grep -Eq '^\s+postgresql:\s*$' <<<"$file_content" || ! grep -A1 -E '^\s+postgresql:\s*$' <<<"$file_content" | grep -Eq 'enabled:[[:space:]]*false'; then
  fail "$HELMCHART_PATH does not contain 'postgresql: enabled: false' — the bundled PostgreSQL subchart must be disabled; PostgreSQL is managed by postgresql.yml"
fi

# ─── Test 12: redis subchart is disabled (nested YAML, not dot-separated) ────

echo "      - checking redis subchart is disabled (enabled: false)"

if ! grep -Eq '^\s+redis:\s*$' <<<"$file_content" || ! grep -A1 -E '^\s+redis:\s*$' <<<"$file_content" | grep -Eq 'enabled:[[:space:]]*false'; then
  fail "$HELMCHART_PATH does not contain 'redis: enabled: false' — the bundled Redis subchart must be disabled; Valkey is used as the Redis-compatible cache"
fi

# ─── Test 13: file contains AUTHENTIK_SECRET_KEY env var ────────────────────

echo "      - checking file contains AUTHENTIK_SECRET_KEY env var"

if ! grep -Fq 'AUTHENTIK_SECRET_KEY' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'AUTHENTIK_SECRET_KEY' — required env var for Authentik cryptographic operations"
fi

# ─── Test 14: file references authentik-secrets secret ──────────────────────

echo "      - checking file references authentik-secrets secret"

if ! grep -Fq 'authentik-secrets' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'authentik-secrets' secret reference — AUTHENTIK_SECRET_KEY must be sourced from the K8s Secret, not hardcoded"
fi

# ─── Test 15: file contains AUTHENTIK_BOOTSTRAP_EMAIL env var ───────────────

echo "      - checking file contains AUTHENTIK_BOOTSTRAP_EMAIL env var"

if ! grep -Fq 'AUTHENTIK_BOOTSTRAP_EMAIL' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'AUTHENTIK_BOOTSTRAP_EMAIL' — required for admin user bootstrap on first startup"
fi

# ─── Test 16: file contains AUTHENTIK_BOOTSTRAP_PASSWORD env var ────────────

echo "      - checking file contains AUTHENTIK_BOOTSTRAP_PASSWORD env var"

if ! grep -Fq 'AUTHENTIK_BOOTSTRAP_PASSWORD' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'AUTHENTIK_BOOTSTRAP_PASSWORD' — required for admin user bootstrap on first startup"
fi

# ─── Test 17: file references authentik-bootstrap-credentials secret ────────

echo "      - checking file references authentik-bootstrap-credentials secret"

if ! grep -Fq 'authentik-bootstrap-credentials' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'authentik-bootstrap-credentials' secret reference — bootstrap credentials must be sourced from the K8s Secret, not hardcoded"
fi

# ─── Test 18: file contains AUTHENTIK_POSTGRESQL__HOST env var ──────────────

echo "      - checking file contains AUTHENTIK_POSTGRESQL__HOST env var"

if ! grep -Fq 'AUTHENTIK_POSTGRESQL__HOST' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'AUTHENTIK_POSTGRESQL__HOST' — required to point Authentik at the app-local PostgreSQL service"
fi

# ─── Test 19: file references authentik-postgresql-credentials secret ────────

echo "      - checking file references authentik-postgresql-credentials secret"

if ! grep -Fq 'authentik-postgresql-credentials' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'authentik-postgresql-credentials' secret reference — PostgreSQL credentials must be sourced from the K8s Secret, not hardcoded"
fi

# ─── Test 20: file contains AUTHENTIK_REDIS__HOST env var ───────────────────

echo "      - checking file contains AUTHENTIK_REDIS__HOST env var"

if ! grep -Fq 'AUTHENTIK_REDIS__HOST' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'AUTHENTIK_REDIS__HOST' — required to point Authentik at the Valkey (Redis-compatible) cache service"
fi

# ─── Test 21: file references valkey-admin-credentials secret ───────────────

echo "      - checking file references valkey-admin-credentials secret"

if ! grep -Fq 'valkey-admin-credentials' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'valkey-admin-credentials' secret reference — Valkey credentials must be sourced from the K8s Secret, not hardcoded"
fi

# ─── Test 22: file contains AUTHENTIK_ERROR_REPORTING__ENABLED env var ───────

echo "      - checking file contains AUTHENTIK_ERROR_REPORTING__ENABLED env var"

if ! grep -Fq 'AUTHENTIK_ERROR_REPORTING__ENABLED' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'AUTHENTIK_ERROR_REPORTING__ENABLED' — error reporting must be explicitly disabled for self-hosted deployments"
fi

# ─── Test 23: file contains server: section with resources ───────────────────

echo "      - checking file contains server: section with resources"

if ! grep -Eq '^\s+server:\s*$' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain a 'server:' section — Authentik server resource limits must be configured explicitly"
fi

if ! grep -Fq 'resources' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'resources' — both server and worker resource limits are required"
fi

# ─── Test 24: file contains worker: section with resources ───────────────────

echo "      - checking file contains worker: section with resources"

if ! grep -Eq '^\s+worker:\s*$' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain a 'worker:' section — Authentik worker must be explicitly configured to ensure blueprint/flow processing is available"
fi

# ─── Test 25: file contains allowPrivilegeEscalation: false ─────────────────

echo "      - checking file contains allowPrivilegeEscalation: false"

if ! grep -Fq 'allowPrivilegeEscalation: false' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'allowPrivilegeEscalation: false' — security hardening required"
fi

# ─── Test 26: file contains capabilities drop section ────────────────────────

echo "      - checking file contains capabilities drop section"

if ! grep -Fq 'capabilities' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'capabilities' security context"
fi

if ! grep -Fq 'drop' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'drop' under capabilities — all capabilities must be dropped"
fi

# ─── Test 27: file contains serviceAccount: with create: false ───────────────

echo "      - checking file contains serviceAccount: create: false"

if ! grep -Eq '^\s+serviceAccount:\s*$' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain a 'serviceAccount:' section — serviceAccount.create must be explicitly set"
fi

if ! grep -A5 -E '^\s+serviceAccount:\s*$' <<<"$file_content" | grep -Eq 'create:[[:space:]]*false'; then
  fail "$HELMCHART_PATH does not contain 'serviceAccount.create: false' — the chart must not create a ServiceAccount; use the cluster default"
fi

# ─── Test 28: file does NOT contain openbao-env ──────────────────────────────

echo "      - checking file does not contain openbao-env (vestigial, intentionally removed)"

if grep -Fq 'openbao-env' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'openbao-env' — this envFrom reference is vestigial for Authentik and must NOT be included per PDR 2026-04-06"
fi

# ─── Test 29: old authentik.yaml raw manifest has been removed ───────────────

echo "      - checking old authentik.yaml raw manifest has been removed"

if [ -f "$OLD_MANIFEST_PATH" ]; then
  fail "Old manifest $OLD_MANIFEST_PATH still exists — it must be removed after Helm migration (workload is now managed by $HELMCHART_PATH)"
fi

# ─── Test 30: chart ingress is disabled (server.ingress.enabled: false) ──────

echo "      - checking chart ingress is disabled (enabled: false)"

if ! grep -Fq 'enabled: false' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'enabled: false' for ingress — the Helm chart's built-in ingress must be disabled in favour of the standalone ingress.yaml"
fi

echo "    - authentik helmchart.yaml configuration is valid"
