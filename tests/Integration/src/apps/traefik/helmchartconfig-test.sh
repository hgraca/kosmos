#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TRAEFIK HELMCHARTCONFIG TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating traefik helmchartconfig-dashboard.yaml"

HELMCHARTCONFIG_PATH="src/apps/traefik/k8s/helmchartconfig-dashboard.yaml"
ARCHITECTURE_PATH=".ai/context/ARCHITECTURE.md"
MAKEFILE_PATH="Makefile"

# ─── Test 1: helmchartconfig-dashboard.yaml file exists ─────────────────────

echo "      - checking helmchartconfig-dashboard.yaml exists"

if [ ! -f "$HELMCHARTCONFIG_PATH" ]; then
  fail "File does not exist at $HELMCHARTCONFIG_PATH"
fi

file_content="$(cat "$HELMCHARTCONFIG_PATH")"

# ─── Test 2: file is a valid HelmChartConfig CRD (kind: HelmChartConfig) ────

echo "      - checking file declares kind: HelmChartConfig"

if ! grep -Eq '^kind:[[:space:]]+HelmChartConfig$' <<<"$file_content"; then
  fail "$HELMCHARTCONFIG_PATH does not contain 'kind: HelmChartConfig'"
fi

# ─── Test 3: file uses apiVersion: helm.cattle.io/v1 ────────────────────────

echo "      - checking file uses apiVersion: helm.cattle.io/v1"

if ! grep -Eq '^apiVersion:[[:space:]]+helm\.cattle\.io/v1$' <<<"$file_content"; then
  fail "$HELMCHARTCONFIG_PATH does not contain 'apiVersion: helm.cattle.io/v1'"
fi

# ─── Test 4: file targets metadata.namespace: kube-system ───────────────────

echo "      - checking file sets metadata.namespace: kube-system"

if ! grep -Eq '^[[:space:]]+namespace:[[:space:]]+kube-system$' <<<"$file_content"; then
  fail "$HELMCHARTCONFIG_PATH does not set 'namespace: kube-system'"
fi

# ─── Test 5: filename matches the helmchart* glob pattern ───────────────────
#
# Story 00's Makefile .apply target uses a helmchart* glob to apply CRDs directly
# without envsubst. The filename 'helmchartconfig-dashboard.yaml' must match
# 'helmchart*' so it is picked up by this glob and not treated as a raw manifest.

echo "      - checking filename matches the helmchart* glob pattern"

filename="$(basename "$HELMCHARTCONFIG_PATH")"

# Bash glob matching: does the filename match 'helmchart*'?
case "$filename" in
  helmchart*)
    : # matches — expected
    ;;
  *)
    fail "Filename '$filename' does not match the 'helmchart*' glob pattern — the .apply target will treat it as a raw manifest and pipe it through envsubst"
    ;;
esac

# ─── Test 6: file contains NO $ variables (envsubst is a no-op) ─────────────
#
# HelmChart/HelmChartConfig CRDs skip envsubst in the Makefile. If the file
# contained ${SOME_VAR} references they would NOT be substituted, causing
# a kubernetes manifest error. Confirm the file is envsubst-safe by having
# no $ characters at all.

echo "      - checking file contains no \$ variables (envsubst-safe)"

if grep -Fq '$' <<<"$file_content"; then
  fail "$HELMCHARTCONFIG_PATH contains a '\$' character — HelmChartConfig files skip envsubst, so any \${VAR} would be left unsubstituted and cause a manifest error"
fi

# ─── Test 7: ARCHITECTURE.md documents HelmChartConfig for k3s-bundled components

echo "      - checking ARCHITECTURE.md documents HelmChartConfig for k3s-bundled components"

if [ ! -f "$ARCHITECTURE_PATH" ]; then
  fail "ARCHITECTURE.md not found at $ARCHITECTURE_PATH"
fi

# The ARCHITECTURE.md Helm Charts section must explicitly state that k3s-bundled
# components (Traefik, CoreDNS) use HelmChartConfig (not HelmChart).
if ! grep -Fq 'HelmChartConfig' "$ARCHITECTURE_PATH"; then
  fail "ARCHITECTURE.md does not document the HelmChartConfig CRD for k3s-bundled components"
fi

# Confirm Traefik is named as an example of a k3s-bundled component
if ! grep -Fq 'Traefik' "$ARCHITECTURE_PATH"; then
  fail "ARCHITECTURE.md does not mention Traefik as a k3s-bundled component using HelmChartConfig"
fi

# ─── Test 8: Makefile .wait-traefik target exists with a rationale comment ──
#
# Task 2 of Story 01 evaluates the .wait-traefik polling loop and concludes the
# wait is necessary for boot resilience (the k3s HelmController must process the
# bundled HelmChart CRD before the Deployment exists). A comment must document
# this rationale so future maintainers understand why the wait cannot be removed.

echo "      - checking Makefile .wait-traefik target exists"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Makefile not found at $MAKEFILE_PATH"
fi

if ! grep -Fq '.wait-traefik:' "$MAKEFILE_PATH"; then
  fail "Makefile does not contain a '.wait-traefik:' target"
fi

echo "      - checking .wait-traefik target contains a comment explaining the wait rationale"

# Extract the .wait-traefik target body
wait_traefik_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^\.wait-traefik:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$wait_traefik_body" ]; then
  fail "Could not read .wait-traefik target body from Makefile"
fi

# The target body must contain a comment (a line starting with optional whitespace + '#')
# explaining why the wait is needed. A bare implementation with no comment is insufficient.
if ! grep -Eq '^[[:space:]]*#' <<<"$wait_traefik_body"; then
  fail ".wait-traefik target has no comment — Task 2 requires a comment explaining why the polling wait is necessary (k3s HelmController must process the bundled HelmChart CRD before the Deployment exists)"
fi

echo "    - traefik helmchartconfig-dashboard.yaml and .wait-traefik target are valid"
