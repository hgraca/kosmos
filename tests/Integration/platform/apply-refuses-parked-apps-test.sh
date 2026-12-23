#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "APPLY GUARD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that an explicit apply cannot bypass an app's markers"

HELPER="src/scripts/app-applies.sh"
[ -f "$HELPER" ] || fail "Missing the shared rule: $HELPER"

echo "      - checking the shared rule reads both markers"
applies() { # <app> <env>
  (TALOS_CLOUD_ENV="$2" bash -c '. "$1"; app_applies "$2"' _ "$HELPER" "$1")
}
if ! applies keycloak local; then
  fail "an app with neither marker must apply everywhere"
fi
if applies smtp4dev staging; then
  fail "smtp4dev must not apply outside its ENVIRONMENTS"
fi
if ! applies smtp4dev local; then
  fail "smtp4dev must apply in local"
fi
if applies openbao local; then
  fail "a DISABLED app must not apply anywhere"
fi

echo "      - checking the public apply path is guarded before any setup"
# The check must come before certificates and the shared cluster secret, or a
# refused app still changes the cluster on its way out.
guard_line="$(grep -n 'require-app-applies APP=' Makefile | cut -d: -f1 | head -1 || true)"
cert_line="$(grep -n '! -f .certs/$(PLATFORM_DOMAIN)-cert.pem' Makefile | cut -d: -f1 | head -1 || true)"
if [ -z "$guard_line" ] || [ -z "$cert_line" ]; then
  fail "the apply target must check the app and set up the certificates"
fi
if [ "$guard_line" -ge "$cert_line" ]; then
  fail "an explicit apply must be refused before the certificates are set up"
fi

echo "      - checking the apply target refuses a parked app"
# The environment is a command-line variable so a checkout's .env cannot
# disagree with the value under test.
refused() { # <app> <env> <file>
  if out="$(make --no-print-directory TALOS_CLOUD_ENV="$2" .apply APP="$1" 2>&1)"; then
    fail "make apply APP=$1 must be refused in $2"
  fi
  case "$out" in
    *"refused: $1"*) ;;
    *) fail "the refusal must name $1, got: $out" ;;
  esac
  case "$out" in
    *"Applying manifests"*) fail "a refused app must not start applying, got: $out" ;;
    *"$3"*) ;;
    *) fail "the refusal must point at $3, got: $out" ;;
  esac
}
refused smtp4dev staging ENVIRONMENTS
refused openbao local DISABLED

echo "    - an explicit apply cannot bypass an app's markers"
