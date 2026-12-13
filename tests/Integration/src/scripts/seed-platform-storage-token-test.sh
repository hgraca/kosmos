#!/usr/bin/env bash
# The storage service administers Garage on a member's behalf, so it needs an
# administration token — never the master one, which administers the cluster.
# Garage shows a new token once and keeps only a hash, so the contract is: the
# token is scoped to the endpoints below, created once, and kept in a Secret; a
# token without its Secret is replaced rather than left unusable.

set -euo pipefail

fail() {
  echo "SEED-PLATFORM STORAGE TOKEN TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the scoped storage administration token in the seed"

SEED="src/scripts/seed-platform.sh"

if [ ! -f "$SEED" ]; then
  fail "Seed script not found: $SEED"
fi

echo "      - checking the token is kept in the Secret the service reads"
if ! grep -Fq 'storage_token_secret="garage-storage-token"' "$SEED"; then
  fail "Seed must store the token in the 'garage-storage-token' Secret"
fi
if ! grep -Fq -- '--from-literal=token=' "$SEED"; then
  fail "Seed must write the token itself into that Secret"
fi

echo "      - checking the token is scoped, not the cluster master token"
# The endpoints the service actually calls are the contract: a missing one is a
# 403 at run time, an extra one is authority nothing needed.
STORAGE="src/apps/sites/storage.js"
if [ ! -f "$STORAGE" ]; then
  fail "Missing the storage service: $STORAGE"
fi
expected_scope="$(grep -oE "(admin|listAll)\('[A-Za-z]+'" "$STORAGE" | sed -E "s/^(admin|listAll)\('//; s/'$//" | sort -u | paste -sd, -)"
[ -n "$expected_scope" ] || fail "The storage service calls no administration endpoint"
actual_scope="$(grep -o 'storage_token_scope="[^"]*"' "$SEED" | head -1 | sed 's/^[^"]*"//; s/"$//')"
if [ -z "$actual_scope" ]; then
  fail "Seed must declare the administration scope it grants: storage_token_scope=\"...\""
fi
if ! grep -Fq -- 'admin-token create --scope "${storage_token_scope}"' "$SEED"; then
  fail "Seed must create a scoped administration token, not reuse garage-credentials"
fi

# Compared as sets: an endpoint missing from the scope is a 403 at run time, and
# one present that nothing calls is authority the service never needed.
missing="$(comm -23 <(tr ',' '\n' <<<"$expected_scope" | sort -u) <(tr ',' '\n' <<<"$actual_scope" | sort -u))"
extra="$(comm -13 <(tr ',' '\n' <<<"$expected_scope" | sort -u) <(tr ',' '\n' <<<"$actual_scope" | sort -u))"
if [ -n "$missing" ]; then
  fail "The storage token is missing endpoints the service calls: $(tr '\n' ' ' <<<"$missing")"
fi
if [ -n "$extra" ]; then
  fail "The storage token grants endpoints nothing calls: $(tr '\n' ' ' <<<"$extra")"
fi

echo "      - checking the master token stays out of the storage service"
if grep -Fq 'garage-credentials' "$SEED"; then
  fail "Seed must not hand the master token to the storage service"
fi

echo "      - checking a token without its Secret is replaced"
if ! grep -Fq 'admin-token list' "$SEED"; then
  fail "Seed must probe the administration token before creating it, so a re-run converges"
fi
if ! grep -Fq 'secret_exists_in_cluster "${storage_token_secret}"' "$SEED"; then
  fail "Seed must treat a missing Secret as a missing token"
fi
if ! grep -Fq 'admin-token delete' "$SEED"; then
  fail "Seed must delete an orphaned token before recreating it — Garage rejects a duplicate name"
fi

echo "      - checking the portal and the sidecar share one bearer token"
if ! grep -Fq 'storage_secret="sites-storage"' "$SEED"; then
  fail "Seed must keep the portal's bearer token in a 'sites-storage' Secret"
fi
if ! grep -Fq -- '--from-literal=token="${storage_bearer}"' "$SEED"; then
  fail "Seed must write the bearer token the portal and the sidecar both read"
fi

echo "      - checking the sidecar never holds the master token"
MANIFEST="src/apps/sites/k8s/storage-service.yaml"
if [ ! -f "$MANIFEST" ]; then
  fail "Missing the storage service's manifest: $MANIFEST"
fi
if grep -Fq 'garage-credentials' "$MANIFEST"; then
  fail "The storage service must read garage-storage-token, never garage-credentials"
fi
if ! grep -Fq 'name: garage-storage-token' "$MANIFEST"; then
  fail "The storage service must read the scoped token this seed creates"
fi
if ! grep -Fq 'name: garage-bucket-quotas' "$MANIFEST"; then
  fail "The storage service must mount the quota policy ConfigMap"
fi

echo "    seed-platform storage token contract is valid"
