#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE SEED SCRIPT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage seed script"

SEED_SCRIPT="src/apps/garage/scripts/seed.sh"

# ============================================================================
# Test 1: seed.sh exists and is executable
# ============================================================================
echo "      - (1) checking seed.sh exists and is executable"
if [ ! -f "$SEED_SCRIPT" ]; then
  fail "Garage seed script does not exist: $SEED_SCRIPT"
fi

if [ ! -x "$SEED_SCRIPT" ]; then
  fail "Garage seed script is not executable: $SEED_SCRIPT"
fi

seed_content=$(cat "$SEED_SCRIPT")

# ============================================================================
# Test 2: Script uses set -euo pipefail
# ============================================================================
echo "      - (2) checking script uses set -euo pipefail"
if ! grep -Fq 'set -euo pipefail' <<< "$seed_content"; then
  fail "Seed script must use 'set -euo pipefail' for safe execution"
fi

# ============================================================================
# Test 3: Script uses kubectl exec to run Garage CLI inside the pod
# ============================================================================
echo "      - (3) checking script uses kubectl exec to run Garage CLI inside the pod"
if ! grep -Eq 'kubectl.*exec' <<< "$seed_content"; then
  fail "Seed script must use 'kubectl exec' to run Garage CLI commands inside the pod"
fi

# ============================================================================
# Test 4: Script references garage layout assign command
# ============================================================================
echo "      - (4) checking script references garage layout assign"
if ! grep -Fq 'garage layout assign' <<< "$seed_content"; then
  fail "Seed script must reference the 'garage layout assign' command to assign the node to a zone/capacity"
fi

# ============================================================================
# Test 5: Script references garage layout apply command
# ============================================================================
echo "      - (5) checking script references garage layout apply"
if ! grep -Fq 'garage layout apply' <<< "$seed_content"; then
  fail "Seed script must reference the 'garage layout apply' command to commit the cluster layout"
fi

# ============================================================================
# Test 6: Script includes an idempotency guard — checks for existing layout
#         before assigning (avoids re-assigning if layout already exists)
# ============================================================================
echo "      - (6) checking script includes idempotency guard for existing layout"
if ! grep -Eq 'layout.*version|already.*assigned|skip|idempoten' <<< "$seed_content"; then
  fail "Seed script must include an idempotency guard that checks for an existing layout before assigning (grep pattern: layout.*version|already.*assigned|skip|idempoten)"
fi

# ============================================================================
# Test 7: Script computes layout version dynamically (must not hardcode --version 1)
#         The version must be incremented from the current layout version, not
#         hardcoded as a fixed literal. This prevents overwriting future layouts.
# ============================================================================
echo "      - (7) checking script dynamically computes layout version (not hardcoded)"
if ! grep -Eq 'version.*=.*\$\(|version.*\+.*1|\$\(\(' <<< "$seed_content"; then
  fail "Seed script must dynamically compute the layout version (must not hardcode --version 1). Use command substitution (version=\$(...)  or arithmetic (\$(()) to derive the next version number."
fi

# ============================================================================
# Test 8: Script references garage node id or garage status to discover node ID
# ============================================================================
echo "      - (8) checking script references garage node id or garage status"
if ! grep -Eq 'garage node id|garage status' <<< "$seed_content"; then
  fail "Seed script must reference 'garage node id' or 'garage status' to dynamically discover the node ID before assigning the layout"
fi

# ============================================================================
# Test 9: Script uses --kubeconfig ".kube/config" for kubectl calls
# ============================================================================
echo "      - (9) checking script uses --kubeconfig \".kube/config\""
if ! grep -Fq -- '--kubeconfig ".kube/config"' <<< "$seed_content"; then
  fail "Seed script must use '--kubeconfig \".kube/config\"' for consistent kubeconfig path"
fi

# ============================================================================
# Test 10: Script uses TALOS_CLOUD_NAMESPACE with default talos-cloud
# ============================================================================
echo "      - (10) checking script uses TALOS_CLOUD_NAMESPACE with default 'talos-cloud'"
if ! grep -Eq 'TALOS_CLOUD_NAMESPACE.*:-.*talos-cloud' <<< "$seed_content"; then
  fail "Seed script must use TALOS_CLOUD_NAMESPACE with default 'talos-cloud' (e.g. TALOS_CLOUD_NAMESPACE=\"\${TALOS_CLOUD_NAMESPACE:-talos-cloud}\")"
fi

# ============================================================================
# Test 11: Script uses kubectl wait --for=jsonpath to wait for pod readiness
#          Garage must be Running before CLI commands are issued.
#          The script uses jsonpath phase=Running (not rollout status) because
#          the readiness probe returns 503 until the layout is applied —
#          a chicken-and-egg that makes rollout status hang forever.
# ============================================================================
echo "      - (11) checking script uses kubectl wait --for=jsonpath for pod readiness"
if ! grep -Eq -- 'wait.*--for.*jsonpath|wait.*--for=jsonpath' <<< "$seed_content"; then
  fail "Seed script must use 'kubectl wait --for=jsonpath' to wait for pod readiness before issuing Garage CLI commands (grep pattern: wait.*--for.*jsonpath)"
fi

# ============================================================================
# Test 12: Script references zone dc1
#          The single-node cluster layout must assign the node to zone dc1
# ============================================================================
echo "      - (12) checking script references zone 'dc1'"
if ! grep -Fq 'dc1' <<< "$seed_content"; then
  fail "Seed script must reference zone 'dc1' in the layout assign command (e.g. --zone dc1)"
fi

# ============================================================================
# Test 13: Script references capacity 1G
#          The layout assign command must declare at least 1G of capacity
# ============================================================================
echo "      - (13) checking script references capacity '1G'"
if ! grep -Fq '1G' <<< "$seed_content"; then
  fail "Seed script must reference capacity '1G' in the layout assign command (e.g. --capacity 1G)"
fi

# ============================================================================
# Test 14: Script uses absolute path /garage for the binary
#          The 'garage' binary is not on PATH in the dxflrs/garage image.
#          Using the bare 'garage' name causes "executable file not found in $PATH".
# ============================================================================
echo "      - (14) checking script uses absolute path '/garage' for the Garage binary"
if ! grep -Fq -- '-- /garage' <<< "$seed_content"; then
  fail "Seed script must use absolute path '-- /garage' for the Garage binary — bare 'garage' is not on PATH in dxflrs/garage image"
fi

echo "    - garage seed script is valid"
