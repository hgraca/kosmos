#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK WORKER RUNTIME REQUIREMENTS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik worker runtime requirements"

AUTHENTIK_MANIFEST="src/apps/authentik/k8s/authentik.yaml"

if [ ! -f "$AUTHENTIK_MANIFEST" ]; then
  fail "Missing Authentik workload manifest: $AUTHENTIK_MANIFEST"
fi

echo "      - checking worker process is declared"
if ! grep -Eq '^[[:space:]]*-[[:space:]]*worker([[:space:]]|$)' "$AUTHENTIK_MANIFEST"; then
  fail "Missing Authentik worker process (args: worker). Without a worker, bootstrap/default-flow tasks can remain unprocessed and login redirects can end in 404."
fi

echo "    - authentik worker runtime requirements are valid"
