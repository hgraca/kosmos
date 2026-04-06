#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VALKEY HELMCHART CONFIGURATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating valkey helmchart.yaml configuration"

HELMCHART_PATH="src/apps/valkey/k8s/helmchart.yaml"
OLD_MANIFEST_PATH="src/apps/valkey/k8s/valkey.yaml"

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

# ─── Test 8: file contains fullnameOverride: valkey ─────────────────────────

echo "      - checking file contains fullnameOverride: valkey"

if ! grep -Fq 'fullnameOverride: valkey' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'fullnameOverride: valkey' — required to preserve predictable Service DNS name other apps depend on"
fi

# ─── Test 9: file contains official valkey/valkey image (not bitnami/valkey) ─

echo "      - checking file contains official valkey/valkey image reference (not bitnami/valkey)"

if ! grep -Eq 'repository:[[:space:]]*valkey/valkey([[:space:]]|$)' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'repository: valkey/valkey' — must use the official valkey image, not bitnami/valkey"
fi

if grep -Eq 'repository:[[:space:]]*bitnami/valkey' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'repository: bitnami/valkey' — the official valkey/valkey image must be used, not the Bitnami variant"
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

# ─── Test 11: file contains existingClaim: valkey-data-pvc ───────────────────

echo "      - checking file contains existingClaim: valkey-data-pvc"

if ! grep -Fq 'existingClaim: valkey-data-pvc' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'existingClaim: valkey-data-pvc' — must reuse the pre-existing PVC to preserve data during Helm migration"
fi

# ─── Test 12: file references valkey-admin-credentials secret ────────────────

echo "      - checking file references valkey-admin-credentials secret"

if ! grep -Fq 'valkey-admin-credentials' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'valkey-admin-credentials' secret reference — admin credentials must be injected via secretKeyRef"
fi

# ─── Test 13: file contains VALKEY_ADMIN_USERNAME env var name ───────────────

echo "      - checking file contains VALKEY_ADMIN_USERNAME env var name"

if ! grep -Fq 'VALKEY_ADMIN_USERNAME' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'VALKEY_ADMIN_USERNAME' — required env var for Valkey admin authentication"
fi

# ─── Test 14: file contains VALKEY_ADMIN_PASSWORD env var name ───────────────

echo "      - checking file contains VALKEY_ADMIN_PASSWORD env var name"

if ! grep -Fq 'VALKEY_ADMIN_PASSWORD' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'VALKEY_ADMIN_PASSWORD' — required env var for Valkey admin authentication"
fi

# ─── Test 15: file does NOT contain openbao-env ──────────────────────────────

echo "      - checking file does not contain openbao-env (vestigial, intentionally removed)"

if grep -Fq 'openbao-env' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'openbao-env' — this envFrom reference is vestigial for Valkey and must NOT be included per PDR 2026-04-06"
fi

# ─── Test 16: old valkey.yaml raw manifest has been removed ──────────────────

echo "      - checking old valkey.yaml raw manifest has been removed"

if [ -f "$OLD_MANIFEST_PATH" ]; then
  fail "Old manifest $OLD_MANIFEST_PATH still exists — it must be removed after Helm migration (workload is now managed by $HELMCHART_PATH)"
fi

# ─── Test 17: file contains terminationGracePeriodSeconds ────────────────────

echo "      - checking file contains terminationGracePeriodSeconds"

if ! grep -Fq 'terminationGracePeriodSeconds' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'terminationGracePeriodSeconds' — required for graceful StatefulSet pod shutdown"
fi

# ─── Test 18: file contains architecture: standalone ─────────────────────────

echo "      - checking file contains architecture: standalone"

if ! grep -Fq 'architecture: standalone' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'architecture: standalone' — single-instance Valkey required for this stack"
fi

# ─── Test 19: file contains health probe with valkey-cli and ping ────────────

echo "      - checking file contains health probe using valkey-cli ping"

if ! grep -Fq 'valkey-cli' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'valkey-cli' — health probes must use valkey-cli ping to check readiness"
fi

if ! grep -Fq 'ping' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'ping' — health probes must use valkey-cli ping to check readiness"
fi

# ─── Test 20: file contains mountPath: /data (not /bitnami/valkey/data) ──────

echo "      - checking file contains mountPath: /data (not /bitnami/valkey)"

if ! grep -Eq 'mountPath:[[:space:]]*/data' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'mountPath: /data' data mount path — the official valkey image uses /data, not /bitnami/valkey/data"
fi

if grep -Eq 'mountPath:[[:space:]]*/bitnami/valkey' <<<"$file_content"; then
  fail "$HELMCHART_PATH contains 'mountPath: /bitnami/valkey' — must use '/data' for the official valkey/valkey image"
fi

# ─── Test 21: file contains ACL volume mount (/etc/valkey/acl) ───────────────

echo "      - checking file contains ACL volume mount at /etc/valkey/acl"

if ! grep -Fq '/etc/valkey/acl' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain '/etc/valkey/acl' — ACL file must be mounted at this path for access control"
fi

# ─── Test 22: file references valkey-acl Secret ──────────────────────────────

echo "      - checking file references valkey-acl secret"

if ! grep -Fq 'valkey-acl' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'valkey-acl' secret reference — ACL file must be sourced from the valkey-acl Secret"
fi

# ─── Test 23: file contains --aclfile flag in command or extraFlags ──────────

echo "      - checking file contains --aclfile in command section"

if ! grep -Fq -- '--aclfile' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain '--aclfile' — Valkey must be started with the ACL file argument to enforce user-level access control"
fi

# ─── Test 24: auth section disables built-in single-password authentication ──

echo "      - checking auth section disables built-in single-password authentication"

if ! grep -Eq '^\s+auth:\s*$' <<<"$file_content" || ! grep -A1 -E '^\s+auth:\s*$' <<<"$file_content" | grep -Eq 'enabled:[[:space:]]*false'; then
  fail "$HELMCHART_PATH does not contain 'auth: enabled: false' — Bitnami Valkey chart single-password auth must be disabled in favour of ACL-based authentication"
fi

# ─── Test 25: file contains valkey-server in command section ─────────────────

echo "      - checking file contains valkey-server in command section"

if ! grep -Fq 'valkey-server' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain 'valkey-server' — command override must launch the Valkey server directly using the official image binary"
fi

# ─── Test 26: command contains inline configuration directives ───────────────

echo "      - checking command contains inline configuration directives"

if ! grep -Fq -- '--appendonly' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain '--appendonly' — Valkey must be started with appendonly persistence enabled"
fi

if ! grep -Fq -- '--dir /data' <<<"$file_content"; then
  fail "$HELMCHART_PATH does not contain '--dir /data' — Valkey data directory must be set to /data"
fi

echo "    - valkey helmchart.yaml configuration is valid"
