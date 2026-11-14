#!/usr/bin/env bash
# The seed hands every user an S3 bucket and a key scoped to it. Garage prints a
# new key's secret once, so the contract is: the key is created once, its secret
# is kept in a Secret, and a key that lost its Secret is replaced rather than
# left broken.

set -euo pipefail

fail() {
  echo "SEED-PLATFORM S3 TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the per-user S3 contract in the seed"

SEED="src/scripts/seed-platform.sh"

if [ ! -f "$SEED" ]; then
  fail "Seed script not found: $SEED"
fi

echo "      - checking the bucket and the key are named after the slug"
if ! grep -Fq 'bucket="user-${slug}"' "$SEED"; then
  fail "Seed must derive the bucket from the user's slug: bucket=\"user-\${slug}\""
fi
if ! grep -Fq 'key="user-${slug}"' "$SEED"; then
  fail "Seed must name the S3 key after the user's slug: key=\"user-\${slug}\""
fi

echo "      - checking the key is scoped to the bucket with read and write"
if ! grep -Eq 'garage bucket allow --read --write "\$\{bucket\}" --key "\$\{key\}"' "$SEED"; then
  fail "Seed must grant the user's key read and write on their own bucket only"
fi

echo "      - checking the secret keeps the credentials Garage shows once"
if ! grep -Fq 'secret_name="garage-s3-${slug}"' "$SEED"; then
  fail "Seed must store each key in a 'garage-s3-<slug>' Secret — Garage never shows the secret twice"
fi
for field in access-key-id secret-access-key bucket; do
  if ! grep -Fq -- "--from-literal=${field}=" "$SEED"; then
    fail "Seed must write '$field' into the per-user S3 Secret"
  fi
done

echo "      - checking an existing bucket is not recreated on a later run"
if ! grep -Fq 'garage bucket info "${bucket}"' "$SEED"; then
  fail "Seed must probe the bucket before creating it, so a re-run converges"
fi

echo "      - checking a key without its Secret is replaced"
if ! grep -Fq 'garage key delete --yes "${key}"' "$SEED"; then
  fail "Seed must delete an orphan key before recreating it — Garage rejects a duplicate name"
fi
if ! grep -Fq 'secret_exists_in_cluster "${secret_name}"' "$SEED"; then
  fail "Seed must treat a missing Secret as a missing credential"
fi

echo "      - checking the endpoint surfaced to users is documented"
if ! grep -Fq 'https://s3.kosmos.local' src/scripts/show-credentials.sh; then
  fail "make creds must print the reachable S3 endpoint alongside each per-user key"
fi

echo "    seed-platform S3 contract is valid"
