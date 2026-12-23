#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "POSTGRESQL MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating postgresql manifests"

WORKLOAD="src/apps/postgresql/k8s/postgresql.yaml"
STORAGE="src/apps/postgresql/k8s/storage.yaml"

for file in "$WORKLOAD" "$STORAGE"; do
  if [ ! -f "$file" ]; then
    fail "Missing manifest: $file"
  fi
done

echo "      - checking the image is pinned by digest"
# The old assertion stopped at the patch number and so failed on the *more*
# pinned reference while its message claimed the tag floated. Kept the 17.x major
# as its first condition — a major bump is still a deliberate edit — and it now
# requires the digest.
if ! grep -Eq 'image:[[:space:]]*postgres:17\.[0-9]+@sha256:[0-9a-f]{64}([[:space:]]|$)' "$WORKLOAD"; then
  fail "postgresql must name a digest, not only a tag — a repointed tag moves the data store under the cluster"
fi

echo "      - checking the superuser password comes from a secret"
if ! grep -Fq 'name: postgresql-credentials' "$WORKLOAD"; then
  fail "postgresql must read its credentials from the postgresql-credentials secret"
fi
if grep -Fq 'POSTGRES_PASSWORD:' "$WORKLOAD" && grep -A1 -Fq 'name: POSTGRES_PASSWORD' "$WORKLOAD" | grep -Fq 'value:' ; then
  fail "POSTGRES_PASSWORD must be a secretKeyRef, not a literal value"
fi

echo "      - checking PGDATA is set below the mounted volume"
if ! grep -Fq 'value: /var/lib/postgresql/data/pgdata' "$WORKLOAD"; then
  fail "PGDATA must point inside the mounted data volume"
fi

echo "      - checking readiness is pg_isready, not a TCP probe"
probe_count="$(grep -c 'pg_isready -U postgres -d postgres' "$WORKLOAD")"
if [ "$probe_count" -lt 3 ]; then
  fail "expected startup, readiness and liveness probes using pg_isready (found $probe_count)"
fi

echo "      - checking resource limits and non-root execution"
if ! grep -Fq 'readOnlyRootFilesystem: true' "$WORKLOAD"; then
  fail "postgresql must run with a read-only root filesystem"
fi
if ! grep -Fq 'runAsNonRoot: true' "$WORKLOAD"; then
  fail "the postgresql container must run as non-root"
fi
if ! grep -Eq 'cpu: 1000m' "$WORKLOAD" || ! grep -Fq 'memory: 1Gi' "$WORKLOAD"; then
  fail "postgresql must declare its resource limits"
fi

echo "      - checking persistence is a manual-class hostPath volume"
if ! grep -Fq 'storageClassName: manual' "$STORAGE"; then
  fail "postgresql storage must use the manual storage class"
fi
if ! grep -Fq '${TALOS_CLOUD_PROJECT_ROOT}/storage/databases/postgresql' "$STORAGE"; then
  fail "postgresql must persist under \${TALOS_CLOUD_PROJECT_ROOT}/storage/databases/postgresql"
fi
if ! grep -Fq 'storage: 10Gi' "$STORAGE"; then
  fail "postgresql volume must be sized 10Gi"
fi
if ! grep -Fq 'claimName: postgresql-data-pvc' "$WORKLOAD"; then
  fail "the StatefulSet must mount postgresql-data-pvc"
fi

echo "    - postgresql manifests are valid"

# ─── The plaintext transport is a recorded decision, not an oversight ───────
# Accepted in this app's README with the three conditions that end it. Asserting
# the setting here means switching to TLS is a visible change to the suite, and
# nobody removes the reason without meeting the test that says why it was there.
echo "  - checking the database transport is the recorded plaintext decision"
if ! grep -Fq 'SSL_MODE = disable' src/apps/forgejo/config/app.ini.template; then
  fail "Forgejo no longer disables TLS to Postgres: the README records a plaintext decision and the ending conditions — update both together"
fi
if ! grep -Fq 'The connection is not encrypted' src/apps/postgresql/README.md; then
  fail "the plaintext transport must stay recorded in the postgres README with its ending conditions"
fi
