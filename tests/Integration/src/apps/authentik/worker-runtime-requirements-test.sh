#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK WORKER RUNTIME REQUIREMENTS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik worker runtime requirements"

AUTHENTIK_MANIFEST="src/apps/authentik/k8s/helmchart.yaml"

if [ ! -f "$AUTHENTIK_MANIFEST" ]; then
  fail "Missing Authentik workload manifest: $AUTHENTIK_MANIFEST"
fi

echo "      - checking worker section is declared in helmchart values"
# In the Helm chart (authentik/authentik), the worker component is enabled via a
# top-level `worker:` section in valuesContent. The chart renders the worker Deployment
# automatically — no explicit `args: - worker` is needed in the values.
if ! grep -Eq '^\s+worker:\s*$' "$AUTHENTIK_MANIFEST"; then
  fail "Missing 'worker:' section in Authentik helmchart.yaml valuesContent. Without a worker, blueprint/default-flow tasks remain unprocessed and login redirects end in 404."
fi

echo "    - authentik worker runtime requirements are valid"
