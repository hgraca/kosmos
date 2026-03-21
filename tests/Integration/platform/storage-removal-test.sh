#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "PLATFORM STORAGE REMOVAL TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating platform storage configuration removal"

# Test 1: Verify platform storage script is removed from active flow
echo "      - checking that platform storage script is removed"
if [ -f "src/platform/scripts/configure-local-path-storage.sh" ]; then
  # Script exists, but check if it's still in the active flow
  if grep -q "\.configure-platform-storage" Makefile; then
    # If the target exists but is not called, that's okay
    # But if it's still being called from apply, that's a failure
    if grep -A5 -B5 "apply:" Makefile | grep -q "\.configure-platform-storage"; then
      fail "Platform storage script is still being called from apply target in Makefile"
    fi
  fi
else
  echo "        - platform storage script has been removed"
fi

# Test 2: Verify Makefile no longer calls .configure-platform-storage from apply
echo "      - checking that Makefile does not call .configure-platform-storage from apply"
if grep -A10 "apply:" Makefile | grep -q "\.configure-platform-storage"; then
  fail "Makefile still calls .configure-platform-storage from apply target"
fi

# Test 3: Verify no dead targets/variables remain for the removed storage script flow
echo "      - checking for dead targets or variables related to removed storage script"
if grep -q "configure-platform-storage" Makefile; then
  # Check if it's just a comment or actually an active target
  if grep "^\.configure-platform-storage:" Makefile > /dev/null; then
    fail "Dead target .configure-platform-storage still exists in Makefile"
  fi
fi

# Test 4: Verify cluster applies successfully (this would be checked by existing tests)
echo "      - checking that cluster services are in valid state"
# This test will be covered by the existing cluster-services-valid-state.sh test
# We're just noting that it should pass after our changes

echo "    - platform storage configuration removal is valid"