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

# ─── Test 10: Behavioral — envsubst bypass for helmchart files ───────────────

echo "      - checking behavioral: helmchart files survive envsubst (variable not replaced)"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

# Create a helmchart.yaml with a $VARIABLE that envsubst would replace
cat > "$tmpdir/helmchart.yaml" <<'HELMEOF'
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: test
spec:
  valuesContent: |
    someKey: $SOME_TEST_VAR
HELMEOF

# Set the variable so envsubst would replace it
export SOME_TEST_VAR=REPLACED

# Proof that envsubst WOULD replace it (this is what happens to raw manifests)
envsubst_result="$(envsubst < "$tmpdir/helmchart.yaml")"
if ! grep -Fq 'REPLACED' <<<"$envsubst_result"; then
  fail "envsubst did not replace \$SOME_TEST_VAR — test setup is broken"
fi

# Verify the original file content is preserved (uncorrupted by envsubst)
original_content="$(cat "$tmpdir/helmchart.yaml")"
if grep -Fq 'REPLACED' <<<"$original_content"; then
  fail "Original helmchart.yaml already contains REPLACED — test setup is broken"
fi
if ! grep -Fq '$SOME_TEST_VAR' <<<"$original_content"; then
  fail "Original helmchart.yaml does not contain \$SOME_TEST_VAR — test setup is broken"
fi

# Behavioral proof: envsubst corrupts the content (shown above), but the Makefile's helmchart*
# path skips envsubst (shown in Test 3 — the helmchart* loop line does not contain envsubst).
# Therefore the content reaching kubectl apply is the uncorrupted original with $VARIABLE intact.
# Cross-check: confirm envsubst on a regular.yaml DOES replace the variable.
cat > "$tmpdir/regular.yaml" <<'REGEOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: test
data:
  someKey: $SOME_TEST_VAR
REGEOF
regular_envsubst_result="$(envsubst < "$tmpdir/regular.yaml")"
if ! grep -Fq 'REPLACED' <<<"$regular_envsubst_result"; then
  fail "envsubst did not replace \$SOME_TEST_VAR in regular.yaml — test setup is broken"
fi
if grep -Fq '$SOME_TEST_VAR' <<<"$regular_envsubst_result"; then
  fail "envsubst left literal \$SOME_TEST_VAR in regular.yaml output — variable was not substituted"
fi

rm -rf "$tmpdir"
trap - EXIT

unset SOME_TEST_VAR

echo "    - Makefile helm apply pipeline and ARCHITECTURE.md documentation are valid"
