#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK ADMIN LOGIN RECOVERY CONTRACT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik deterministic admin-login recovery contract"

RECOVERY_SCRIPT="src/apps/authentik/scripts/recover-admin-login.sh"
AUTHENTIK_README="src/apps/authentik/README.md"

echo "      - checking recovery script exists and is executable"
if [ ! -x "$RECOVERY_SCRIPT" ]; then
  fail "Missing executable recovery script: $RECOVERY_SCRIPT"
fi

echo "      - checking recovery script has explicit runtime reset behavior"
if ! grep -Fq 'authentik-bootstrap-credentials' "$RECOVERY_SCRIPT"; then
  fail "Recovery script must consume credentials from authentik-bootstrap-credentials (secret-first source of truth)"
fi

if ! grep -Eq 'kubectl.+exec.+authentik|kubectl.+exec.+deploy/authentik' "$RECOVERY_SCRIPT"; then
  fail "Recovery script must execute an in-cluster Authentik runtime password reset command"
fi

echo "      - checking recovery workflow documentation"
if [ ! -f "$AUTHENTIK_README" ]; then
  fail "Missing Authentik README: $AUTHENTIK_README"
fi

if ! grep -Eiq 'recover|recovery|reset' "$AUTHENTIK_README"; then
  fail "Authenik README must document deterministic admin-login recovery workflow"
fi

if ! grep -Fq 'recover-admin-login.sh' "$AUTHENTIK_README"; then
  fail "Authenik README must document how to run recover-admin-login.sh"
fi

echo "    - authentik deterministic admin-login recovery contract is valid"
