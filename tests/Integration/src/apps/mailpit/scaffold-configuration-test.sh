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

echo "      - checking mailpit reaches one developer's cluster only"
# An unauthenticated inbox may not sit on anything shared, and staging is where a
# credential stops being disposable. The realm's mail transport derives from this
# same file, so the deployment and the identity provider cannot drift apart.
if ! grep -qw "local" "$ROOT/ENVIRONMENTS"; then
  fail "ENVIRONMENTS must allow local"
fi
for env in staging prod dev; do
  if grep -qw "$env" "$ROOT/ENVIRONMENTS"; then
    fail "mailpit must not be applied to $env"
  fi
done

echo "      - checking the Makefile honours ENVIRONMENTS"
if ! grep -Fq 'app_applies' Makefile; then
  fail "the apply loop must decide with the shared app_applies rule"
fi
if [ ! -f "src/scripts/app-applies.sh" ]; then
  fail "the shared rule lives in src/scripts/app-applies.sh"
fi
if ! grep -Fq 'KOSMOS_ENV' Makefile; then
  fail "the Makefile must define KOSMOS_ENV"
fi

echo "      - checking the image is pinned"
if ! grep -Fq 'image: axllent/mailpit:v' "$ROOT/k8s/mailpit.yaml"; then
  fail "mailpit must run a pinned image"
fi

echo "    - mailpit scaffold is valid"
