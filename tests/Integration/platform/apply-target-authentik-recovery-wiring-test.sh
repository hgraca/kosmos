#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "APPLY TARGET AUTHENTIK RECOVERY WIRING TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating apply target wires Authentik admin login recovery"

MAKEFILE_PATH="Makefile"
RECOVERY_SCRIPT="src/apps/authentik/scripts/recover-admin-login.sh"

# ─── Test 1: Recovery script exists and is executable ───────────────────────

echo "      - checking recovery script exists and is executable"

if [ ! -f "$RECOVERY_SCRIPT" ]; then
  fail "Missing recovery script: $RECOVERY_SCRIPT"
fi

if [ ! -x "$RECOVERY_SCRIPT" ]; then
  fail "Recovery script is not executable: $RECOVERY_SCRIPT"
fi

# ─── Test 2: Makefile apply target calls recover-admin-login.sh ─────────────

echo "      - checking apply target calls recover-admin-login.sh"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

apply_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^apply:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$apply_target_body" ]; then
  fail "Could not read apply target body from Makefile"
fi

if ! grep -Eq 'recover-admin-login\.sh' <<<"$apply_target_body"; then
  fail "apply target does not call recover-admin-login.sh"
fi

# ─── Test 3: Call is conditional (only runs if script exists and is executable) ─

echo "      - checking recover-admin-login.sh call is conditional"

if ! grep -Eq 'if \[ -x .+recover-admin-login\.sh' <<<"$apply_target_body"; then
  fail "apply target must call recover-admin-login.sh conditionally: if [ -x \"src/apps/authentik/scripts/recover-admin-login.sh\" ]; then ..."
fi

# ─── Test 4: Call occurs after .wait-traefik and creds ──────────────────────
# The acceptance criteria require recovery to run after all manifests and seeds
# have been applied and after Traefik rollout confirmation.

echo "      - checking recover-admin-login.sh call appears after .wait-traefik"

wait_traefik_line="$(grep -n '\.wait-traefik' "$MAKEFILE_PATH" | awk -F: '$0 ~ /apply/ || NR > 0 {print $1; exit}')"
# Use full Makefile line numbers to compare ordering
wait_traefik_in_apply="$(grep -n '\.wait-traefik' "$MAKEFILE_PATH" | awk -F: 'NR==1{print $1}')"
recover_line="$(grep -n 'recover-admin-login\.sh' "$MAKEFILE_PATH" | awk -F: 'NR==1{print $1}')"

if [ -z "$wait_traefik_in_apply" ]; then
  fail "Makefile apply target does not contain .wait-traefik call"
fi

if [ -z "$recover_line" ]; then
  fail "Makefile does not reference recover-admin-login.sh"
fi

if [ "$recover_line" -le "$wait_traefik_in_apply" ]; then
  fail "recover-admin-login.sh call (line $recover_line) must appear AFTER .wait-traefik (line $wait_traefik_in_apply) in the apply target"
fi

echo "    - apply target Authentik admin login recovery wiring is valid"
