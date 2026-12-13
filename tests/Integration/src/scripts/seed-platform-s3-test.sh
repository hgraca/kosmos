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

echo "      - checking a bucket is never adopted for another account"
# A bucket that already exists is granted on only when every key on it is this
# user's; otherwise one account would be handed another member's bucket.
if ! grep -Fq 'bucket_foreign_keys "${bucket}" "${key}"' "$SEED"; then
  fail "Seed must verify a bucket's grants before granting on it"
fi
if ! grep -Fq 'refusing to give ${user} a bucket that is not theirs' "$SEED"; then
  fail "Seed must fail loudly when a bucket carries another member's key"
fi
if ! grep -Fq 'garage json-api GetBucketInfo' "$SEED"; then
  fail "Seed must read a bucket's grants from Garage's JSON API, not a human-formatted table"
fi

echo "      - checking every bucket earns the quota policy's default"
QUOTAS="src/apps/garage/config/bucket-quotas.json"
if [ ! -f "$QUOTAS" ]; then
  fail "Missing the bucket quota policy: $QUOTAS"
fi
if [ "$(jq -r '.default.maxSize' "$QUOTAS")" != "104857600" ]; then
  fail "The default bucket quota must be 100 MiB (104857600 bytes), one figure for the seed and the storage service"
fi
if [ "$(jq -r '.byAccountType | type' "$QUOTAS")" != "object" ]; then
  fail "The quota policy must keep a byAccountType object for the per-account-type overrides that follow"
fi
if ! grep -Fq 'quotas_file="src/apps/garage/config/bucket-quotas.json"' "$SEED"; then
  fail "The seed must read the one quota policy file the storage service also reads"
fi
if ! grep -Eq 'garage bucket set-quotas "\$\{bucket\}"' "$SEED"; then
  fail "The seed must apply the quota policy to each user's bucket"
fi

echo "      - checking the quota policy reaches the storage service"
if [ ! -x src/apps/garage/scripts/set-config.sh ]; then
  fail "The policy must be published as a ConfigMap: src/apps/garage/scripts/set-config.sh"
fi
if ! grep -Fq 'garage-bucket-quotas' src/apps/garage/scripts/set-config.sh; then
  fail "The ConfigMap the storage service mounts must be named garage-bucket-quotas"
fi

echo "    seed-platform S3 contract is valid"
