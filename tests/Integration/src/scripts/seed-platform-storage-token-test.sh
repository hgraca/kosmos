#!/usr/bin/env bash
# The gateway administration API is bearer-protected. The seed mints that bearer
# once into the Secret the gateway and the storage service read, rolls both when
# it changes, and the portal and the storage service keep sharing their own
# bearer separately.

set -euo pipefail

fail() {
  echo "SEED-PLATFORM STORAGE TOKEN TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the storage gateway administration token in the seed"

SEED="src/scripts/seed-platform.sh"
[ -f "$SEED" ] || fail "Seed script not found: $SEED"

echo "      - checking the gateway administration bearer is minted once and kept"
grep -Fq 'gateway_secret="s3-gateway"' "$SEED" ||
  fail "Seed must keep the gateway administration token in the 's3-gateway' Secret"
grep -Fq -- '--from-literal=admin-token="${gateway_admin_token}"' "$SEED" ||
  fail "Seed must write the administration bearer itself"
grep -Fq 'gateway_admin_token="${gateway_admin_token:-$(openssl rand -hex 32)}"' "$SEED" ||
  fail "Seed must mint the administration bearer when it is absent, not read a template"

echo "      - checking the gateway is rolled and awaited once the token exists"
grep -Fq 'for workload in s3-gateway sites-storage; do' "$SEED" ||
  fail "Seed must roll both the gateway and the storage service when the token changes"
grep -Fq 'rollout status deployment/s3-gateway --timeout=180s' "$SEED" ||
  fail "Seed must wait for the gateway rollout before using its administration API"
grep -Fq 'talos-cloud-gateway-token-hash' "$SEED" ||
  fail "Seed must annotate the deployments so a changed token rolls the pods"

echo "      - checking the administration CLI runs inside the gateway pod"
grep -Fq 'exec -i deployment/s3-gateway -- node /app/admin-cli.js' "$SEED" ||
  fail "Seed must call the administration API through the gateway pod's CLI"

echo "      - checking the portal and the sidecar share one bearer token"
grep -Fq 'storage_secret="sites-storage"' "$SEED" ||
  fail "Seed must keep the portal's bearer token in a 'sites-storage' Secret"
grep -Fq -- '--from-literal=token="${storage_bearer}"' "$SEED" ||
  fail "Seed must write the bearer token the portal and the sidecar both read"
grep -Fq -- '--from-literal=import-token="${storage_import_bearer}"' "$SEED" ||
  fail "Seed must write the narrower bearer the importer reads"

echo "      - checking a reissued token reaches the running pods"
grep -Fq 'storage_hash="$(printf '\''%s'\'' "${storage_bearer}${storage_import_bearer}${storage_admin}"' "$SEED" ||
  fail "The rollout annotation must cover both bearers and the administration token"
grep -Fq 'for workload in sites sites-storage sites-importer; do' "$SEED" ||
  fail "Seed must roll every pod that reads the storage bearer"

echo "      - checking the sidecar reads only the gateway's token, never Garage's"
MANIFEST="src/apps/sites/k8s/storage-service.yaml"
[ -f "$MANIFEST" ] || fail "Missing the storage service's manifest: $MANIFEST"
if grep -Fq 'garage-credentials' "$MANIFEST"; then
  fail "The storage service must never read garage-credentials"
fi
if grep -Fq 'garage-storage-token' "$MANIFEST"; then
  fail "The storage service must read the gateway token, not the retired Garage token"
fi
grep -Fq 'name: s3-gateway' "$MANIFEST" ||
  fail "The storage service must read the gateway administration token Secret"
grep -Fq 'name: s3-gateway-bucket-quotas' "$MANIFEST" ||
  fail "The storage service must mount the quota policy ConfigMap"

echo "    seed-platform storage token contract is valid"
