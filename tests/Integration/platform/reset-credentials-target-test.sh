#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "RESET CREDENTIALS TARGET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating reset-credentials target"

MAKEFILE_PATH="Makefile"
RESET_SCRIPT="src/scripts/reset-credentials.sh"

# ─── Test 1: Makefile target exists and calls the script ────────────────────

echo "      - checking reset-credentials target exists in Makefile"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

reset_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^reset-credentials:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$reset_target_body" ]; then
  fail "reset-credentials target not found in Makefile"
fi

echo "      - checking reset-credentials target calls src/scripts/reset-credentials.sh"

if ! grep -Eq 'src/scripts/reset-credentials\.sh' <<<"$reset_target_body"; then
  fail "Makefile reset-credentials target does not call src/scripts/reset-credentials.sh"
fi

# ─── Test 2: Script exists and is executable ────────────────────────────────

echo "      - checking reset-credentials script exists and is executable"

if [ ! -f "$RESET_SCRIPT" ]; then
  fail "Missing script: $RESET_SCRIPT"
fi

if [ ! -x "$RESET_SCRIPT" ]; then
  fail "Script is not executable: $RESET_SCRIPT"
fi

# ─── Test 3: Script uses set -euo pipefail ─────────────────────────────────

echo "      - checking script uses set -euo pipefail"

if ! grep -Fq 'set -euo pipefail' "$RESET_SCRIPT"; then
  fail "Script must use 'set -euo pipefail'"
fi

# ─── Test 4: All app set-secrets.sh scripts are covered via loop pattern ────

echo "      - checking script iterates set-secrets.sh for all apps via glob loop"

# The script must use a future-proof glob pattern (not hardcoded app names)
# to iterate over app set-secrets.sh scripts.
if ! grep -Eq 'src/apps/\*/scripts/set-secrets\.sh|src/apps/\*\*/scripts/set-secrets\.sh' "$RESET_SCRIPT"; then
  fail "Script must use a glob loop pattern like 'src/apps/*/scripts/set-secrets.sh' to iterate all apps (not hardcoded app names)"
fi

# ─── Test 5: Valkey per-app secrets are refreshed ───────────────────────────

echo "      - checking script refreshes per-app Valkey credentials via set-app-secrets.sh"

if ! grep -Eq 'set-app-secrets\.sh' "$RESET_SCRIPT"; then
  fail "Script must call set-app-secrets.sh to refresh per-app Valkey credentials (matching .apply-app-secrets pattern)"
fi

# ─── Test 6: Authentik runtime reset via recover-admin-login.sh ─────────────

echo "      - checking script resets Authentik admin password via recover-admin-login.sh"

if ! grep -Eq 'recover-admin-login\.sh' "$RESET_SCRIPT"; then
  fail "Script must call src/apps/authentik/scripts/recover-admin-login.sh to reset Authentik admin password at runtime"
fi

# ─── Test 7: WordPress admin password reset via WP-CLI ──────────────────────

echo "      - checking script resets WordPress admin password via WP-CLI"

if ! grep -Eq 'wp user update' "$RESET_SCRIPT"; then
  fail "Script must contain a 'wp user update' command to reset WordPress admin password at runtime"
fi

if ! grep -Eq '\-\-user_pass' "$RESET_SCRIPT"; then
  fail "Script's WP-CLI user update command must include the --user_pass flag"
fi

# ─── Test 8: Valkey StatefulSet restart via kubectl rollout restart ──────────

echo "      - checking script restarts Valkey via kubectl rollout restart"

if ! grep -Eq 'rollout restart' "$RESET_SCRIPT"; then
  fail "Script must restart Valkey using 'kubectl rollout restart'"
fi

if ! grep -Eiq 'valkey' "$RESET_SCRIPT"; then
  fail "Script must reference 'valkey' in its rollout restart command"
fi

# ─── Test 9: Script restarts dependent app deployments after Valkey restart ──

echo "      - checking script restarts dependent app workloads after Valkey restart"

# Find the line number of the Valkey rollout restart command
valkey_restart_line="$(grep -n 'rollout restart.*valkey\|valkey.*rollout restart' "$RESET_SCRIPT" | head -1 | cut -d: -f1)"

if [ -z "$valkey_restart_line" ]; then
  fail "Could not locate Valkey rollout restart line in $RESET_SCRIPT"
fi

# There must be at least one additional rollout restart command on a later line (for app pods)
app_restart_line="$(awk -v start="$valkey_restart_line" 'NR > start && /rollout restart/ { print NR; exit }' "$RESET_SCRIPT")"

if [ -z "$app_restart_line" ]; then
  fail "Script must contain a 'rollout restart' command for dependent app workloads AFTER the Valkey restart (line $valkey_restart_line)"
fi

# The app restart must NOT reference valkey (it targets app pods, not Valkey itself)
app_restart_cmd="$(awk -v line="$app_restart_line" 'NR == line { print }' "$RESET_SCRIPT")"

if echo "$app_restart_cmd" | grep -Eiq 'valkey'; then
  fail "The post-Valkey 'rollout restart' command (line $app_restart_line) must target app workloads, not Valkey itself"
fi

# Ensure the script uses dynamic discovery (kubectl get deployments,statefulsets) for app workloads
echo "      - checking script uses dynamic discovery for app workload restarts"

if ! grep -Eq 'kubectl.*get.*(deployments,statefulsets|statefulsets,deployments)' "$RESET_SCRIPT"; then
  fail "Script must use dynamic discovery (kubectl get deployments,statefulsets) for app workload restarts, not hardcoded names"
fi

# ─── Test 10: Script waits for app pod restarts to complete ─────────────────

echo "      - checking script waits for app pod rollout to complete after restart"

# Find the line of the first app (non-Valkey) rollout restart
app_restart_line_num="$(awk -v start="$valkey_restart_line" '
  NR > start && /rollout restart/ && !/[Vv]alkey/ { print NR; exit }
' "$RESET_SCRIPT")"

if [ -z "$app_restart_line_num" ]; then
  fail "Could not locate non-Valkey rollout restart line after line $valkey_restart_line in $RESET_SCRIPT"
fi

# There must be a rollout status command for app pods AFTER the app restart
app_status_line="$(awk -v start="$app_restart_line_num" '
  NR > start && /rollout status/ && !/[Vv]alkey/ { print NR; exit }
' "$RESET_SCRIPT")"

if [ -z "$app_status_line" ]; then
  fail "Script must contain a 'rollout status' command for app workloads AFTER the app rollout restart (line $app_restart_line_num)"
fi

# ─── Test 11: App pod restarts happen before runtime resets (Steps 4/5) ──────

echo "      - checking app pod restarts happen before recover-admin-login.sh and wp user update"

# Find recover-admin-login.sh line
recover_line="$(grep -n 'recover-admin-login\.sh' "$RESET_SCRIPT" | head -1 | cut -d: -f1)"

if [ -z "$recover_line" ]; then
  fail "Could not locate recover-admin-login.sh call in $RESET_SCRIPT"
fi

# Find wp user update line
wp_update_line="$(grep -n 'wp user update' "$RESET_SCRIPT" | head -1 | cut -d: -f1)"

if [ -z "$wp_update_line" ]; then
  fail "Could not locate 'wp user update' call in $RESET_SCRIPT"
fi

# The app (non-Valkey) rollout restart must appear before recover-admin-login.sh
if [ "$app_restart_line_num" -ge "$recover_line" ]; then
  fail "App rollout restart (line $app_restart_line_num) must appear BEFORE recover-admin-login.sh (line $recover_line)"
fi

# The app (non-Valkey) rollout restart must appear before wp user update
if [ "$app_restart_line_num" -ge "$wp_update_line" ]; then
  fail "App rollout restart (line $app_restart_line_num) must appear BEFORE 'wp user update' (line $wp_update_line)"
fi

# ─── Test 12: Credentials summary is printed at the end ─────────────────────

echo "      - checking script prints credentials summary at the end"

if ! grep -Eq 'make creds|show-credentials\.sh' "$RESET_SCRIPT"; then
  fail "Script must call 'make creds' or 'show-credentials.sh' at the end to print a credentials summary"
fi

echo "    - reset-credentials target is valid"
