#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MAILPIT SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mailpit scaffold and its environment scope"

ROOT="src/apps/mailpit"

for path in \
  "$ROOT/README.md" \
  "$ROOT/ENVIRONMENTS" \
  "$ROOT/k8s/mailpit.yaml" \
  "$ROOT/k8s/ingress.yaml" \
  "$ROOT/k8s/network-policy.yaml"; do
  if [ ! -e "$path" ]; then
    fail "Missing required mailpit path: $path"
  fi
done

echo "      - checking mailpit never reaches production"
for env in dev staging; do
  if ! grep -qw "$env" "$ROOT/ENVIRONMENTS"; then
    fail "ENVIRONMENTS must allow $env"
  fi
done
if grep -qw "prod" "$ROOT/ENVIRONMENTS"; then
  fail "mailpit must never be applied to production"
fi

echo "      - checking the Makefile honours ENVIRONMENTS"
if ! grep -Fq 'ENVIRONMENTS' Makefile; then
  fail "the apply loop must skip an app whose ENVIRONMENTS does not name the environment"
fi
if ! grep -Fq 'KOSMOS_ENV' Makefile; then
  fail "the Makefile must define KOSMOS_ENV"
fi

echo "      - checking the image is pinned"
if ! grep -Fq 'image: axllent/mailpit:v' "$ROOT/k8s/mailpit.yaml"; then
  fail "mailpit must run a pinned image"
fi

echo "    - mailpit scaffold is valid"
