#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MAKEFILE HELM APPLY PIPELINE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating Makefile .apply target distinguishes HelmChart CRDs from raw manifests"

MAKEFILE_PATH="Makefile"
ARCHITECTURE_PATH=".ai/context/ARCHITECTURE.md"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

if [ ! -f "$ARCHITECTURE_PATH" ]; then
  fail "Missing ARCHITECTURE.md at $ARCHITECTURE_PATH"
fi

# Extract the .apply target body
apply_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^\.apply:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$apply_target_body" ]; then
  fail "Could not read .apply target body from Makefile"
fi

# ─── Test 1: helmchart*.yaml glob pattern exists in .apply target ────────────

echo "      - checking .apply target body contains helmchart*.yaml glob pattern"

if ! grep -Eq 'helmchart\*' <<<"$apply_target_body"; then
  fail ".apply target does not contain a helmchart* glob pattern"
fi

# ─── Test 2: kubectl apply -f used for HelmChart CRDs ───────────────────────

echo "      - checking .apply target body applies helmchart* files via kubectl apply -f"

if ! grep -Eq 'kubectl.*apply.*-f.*hc|kubectl.*apply.*-f.*helmchart' <<<"$apply_target_body"; then
  fail ".apply target does not apply helmchart* files directly via kubectl apply -f"
fi

# ─── Test 3: helmchart* files are NOT piped through envsubst ────────────────

echo "      - checking helmchart* files are NOT processed through envsubst"

# The Makefile line that loops over helmchart*.yaml files (i.e., contains "helmchart*" as a GLOB
# for iteration — "for hc in ...helmchart*...") must NOT also invoke envsubst.
# Note: the raw manifest line may contain "helmchart" as an exclusion filter pattern and also
# "envsubst" — that is fine. We only care that the loop iterating helmchart* files skips envsubst.
helm_loop_line="$(grep 'helmchart\*' <<<"$apply_target_body" | head -1 || true)"
if [ -z "$helm_loop_line" ]; then
  fail "Could not find helmchart* loop line in .apply target body"
fi
if grep -Eq 'envsubst' <<<"$helm_loop_line"; then
  fail ".apply helmchart* loop line also invokes envsubst — HelmChart CRDs must bypass envsubst"
fi

# ─── Test 4: non-helm manifests still use envsubst ──────────────────────────

echo "      - checking .apply target body still processes raw manifests through envsubst"

if ! grep -Eq 'envsubst' <<<"$apply_target_body"; then
  fail ".apply target does not contain envsubst — raw manifests must still be processed through envsubst"
fi

# ─── Test 5: helm CRD apply line appears BEFORE the envsubst apply line ─────

echo "      - checking helm CRD apply appears before raw manifest envsubst apply"

# Get line numbers within the .apply target body
helm_apply_line="$(grep -n 'helmchart\*' <<<"$apply_target_body" | head -1 | cut -d: -f1 || true)"
envsubst_apply_line="$(grep -n 'envsubst' <<<"$apply_target_body" | head -1 | cut -d: -f1 || true)"

if [ -z "$helm_apply_line" ]; then
  fail "Could not locate helmchart* apply line in .apply target body"
fi

if [ -z "$envsubst_apply_line" ]; then
  fail "Could not locate envsubst apply line in .apply target body"
fi

if [ "$helm_apply_line" -ge "$envsubst_apply_line" ]; then
  fail "Helm CRD apply (line $helm_apply_line in .apply body) must appear BEFORE raw manifest envsubst apply (line $envsubst_apply_line in .apply body)"
fi

# ─── Test 6: ARCHITECTURE.md contains a Helm Charts section ─────────────────

echo "      - checking ARCHITECTURE.md contains a Helm Charts section"

if ! grep -Eiq 'helm charts?' "$ARCHITECTURE_PATH"; then
  fail "ARCHITECTURE.md does not contain a 'Helm Charts' section"
fi

# ─── Test 7: ARCHITECTURE.md documents helmchart.yaml naming convention ─────

echo "      - checking ARCHITECTURE.md documents helmchart.yaml naming convention"

if ! grep -Fq 'helmchart.yaml' "$ARCHITECTURE_PATH"; then
  fail "ARCHITECTURE.md does not document the helmchart.yaml naming convention"
fi

# ─── Test 8: ARCHITECTURE.md documents existingClaim PVC migration pattern ──

echo "      - checking ARCHITECTURE.md documents existingClaim PVC migration pattern"

if ! grep -Fq 'existingClaim' "$ARCHITECTURE_PATH"; then
  fail "ARCHITECTURE.md does not document the existingClaim PVC migration pattern"
fi

# ─── Test 9: ARCHITECTURE.md documents kube-system namespace requirement ─────

echo "      - checking ARCHITECTURE.md documents kube-system namespace for HelmChart CRDs"

if ! grep -Fq 'kube-system' "$ARCHITECTURE_PATH"; then
  fail "ARCHITECTURE.md does not mention the kube-system namespace requirement for HelmChart CRDs"
fi

# ─── Test 10: Behavioral — helmchart* files bypass envsubst ─────────────────

echo "      - checking behavioral: helmchart* apply path uses direct kubectl apply -f (no envsubst pipe)"

# The structural guarantee: the helmchart* branch must use `kubectl apply -f "$$hc"` or similar
# (direct file reference, not piped from envsubst), while the raw manifest branch uses
# `envsubst ... | kubectl apply -f -` (piped from envsubst, note the trailing `-`).
#
# Extract the line in .apply that handles helmchart* files and the line that handles others.
helm_crd_line="$(grep 'helmchart\*' <<<"$apply_target_body" | head -1 || true)"
envsubst_line="$(grep 'envsubst' <<<"$apply_target_body" | head -1 || true)"

if [ -z "$helm_crd_line" ]; then
  fail "Could not extract helmchart* apply line from .apply target body"
fi

if [ -z "$envsubst_line" ]; then
  fail "Could not extract envsubst apply line from .apply target body"
fi

# The helmchart* line must apply a file directly: kubectl apply -f <something-not-stdin>
# i.e., it must NOT end with `kubectl apply -f -` (stdin from envsubst pipe)
if grep -Eq 'kubectl[[:space:]].*apply[[:space:]].*-f[[:space:]]+-' <<<"$helm_crd_line"; then
  fail "HelmChart CRD apply line uses 'kubectl apply -f -' (stdin), which implies envsubst piping. Must use direct file path instead."
fi

# The envsubst line must pipe into kubectl apply -f - (stdin)
if ! grep -Eq 'envsubst.*\|.*kubectl.*apply.*-f[[:space:]]+-|envsubst.*\|.*kubectl.*-f[[:space:]]+-' <<<"$envsubst_line"; then
  fail "Raw manifest apply line does not pipe envsubst output into 'kubectl apply -f -'"
fi

echo "    - Makefile helm apply pipeline and ARCHITECTURE.md documentation are valid"
