#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "CROWDSEC SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating crowdsec module layout"

ROOT="src/apps/crowdsec"

for path in \
  "$ROOT/README.md" \
  "$ROOT/k8s/helmchart.yaml" \
  "$ROOT/k8s/network-policy.yaml" \
  "$ROOT/k8s/storage.yaml"; do
  if [ ! -e "$path" ]; then
    fail "Missing required crowdsec path: $path"
  fi
done

echo "      - checking crowdsec is applied in every environment"
for marker in ENVIRONMENTS DISABLED; do
  [ ! -e "$ROOT/$marker" ] ||
    fail "$marker must not exist: the edge protection applies to every environment"
done

echo "      - checking the Makefile applies it through the shared gate"
if ! grep -Fq 'app_applies' Makefile; then
  fail "the apply loop must decide with the shared app_applies rule"
fi
if ! grep -Fq 'TALOS_CLOUD_ENV' Makefile; then
  fail "the Makefile must define TALOS_CLOUD_ENV"
fi

echo "      - checking the app owns no scripts it does not need"
for dir in tofu migration; do
  [ ! -e "$ROOT/$dir" ] || fail "$dir is a compose-era placeholder nothing reads"
done

echo "    - crowdsec module layout is valid"
