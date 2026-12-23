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
if ! grep -Eq 'garage bucket allow --read --write "\$\{bucket\}" --key "\$\{access_key_id\}"' "$SEED"; then
  fail "Seed must grant by access-key id: a name is not unique"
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

echo "      - checking a key is resolved before one is made"
# A Secret that still names a live key is kept; a stale one is repaired from the
# admin API; only when neither finds a key is one created — and a name left over
# is cleared by id first, because names are not unique.
if ! grep -Fq 'grep -qx "${stored_id}" <<<"${key_ids}"' "$SEED"; then
  fail "Seed must check the Secret's id against the ids Garage knows"
fi
if ! grep -Fq 'garage_key_secret "${access_key_id}"' "$SEED"; then
  fail "Seed must repair a half-written Secret from the key's own record"
fi
# A Secret that names no key of this account's is not evidence: the bucket is
# refused, never re-keyed or handed to whatever key the name happens to match.
if ! grep -Fq 'names no key of this account' "$SEED"; then
  fail "Seed must fail closed when the account's key cannot be verified"
fi
if grep -Fq 'named_grants' "$SEED"; then
  fail "Seed must not adopt a key because its name appears on the bucket's grants"
fi
# Deleting by name could revoke a key granted elsewhere; the seed stops instead.
if ! grep -Fq 'does not name it; resolve that key by hand' "$SEED"; then
  fail "Seed must fail closed on a clashing key rather than revoke it by name"
fi
if grep -Fq 'garage key delete --yes "${stale_id}"' "$SEED"; then
  fail "Seed must not delete a key it only knows by name"
fi


echo "      - checking the endpoint surfaced to users is documented"
if ! grep -Fq 'https://s3.talos-cloud.local' src/scripts/show-credentials.sh; then
  fail "make creds must print the reachable S3 endpoint alongside each per-user key"
fi

echo "      - checking a bucket is never adopted for another account"
# A bucket that already exists is granted on only when every key on it is this
# user's; otherwise one account would be handed another member's bucket.
if ! grep -Fq 'granted="$(bucket_keys "${bucket}")"' "$SEED"; then
  fail "Seed must verify a bucket's grants before granting on it"
fi
if ! grep -Fq 'refusing to give ${user} a bucket that is not theirs' "$SEED"; then
  fail "Seed must fail loudly when a bucket carries another member's key"
fi
if ! grep -Fq 'refusing to adopt it' "$SEED"; then
  fail "Seed must refuse a bucket that exists without this user's own grant"
fi
# Garage key names are not unique, so a grant is this account's only by its id.
if ! grep -Fq "keys[] | \"\(.accessKeyId) \(.name)\"" "$SEED"; then
  fail "Seed must read a bucket's grants by access-key id, not by name"
fi
if ! grep -Fq 'grep -q "^${access_key_id} "' "$SEED"; then
  fail "Seed must match its own access-key id against the bucket's grants"
fi
if ! grep -Fq 'garage json-api GetBucketInfo' "$SEED"; then
  fail "Seed must read a bucket's grants from Garage's JSON API, not a human-formatted table"
fi

echo "      - checking every bucket earns the quota policy's default"
QUOTAS="src/apps/garage/config/bucket-quotas.json"
if [ ! -f "$QUOTAS" ]; then
  fail "Missing the bucket quota policy: $QUOTAS"
fi
if [ "$(jq -r '.default.maxSize' "$QUOTAS")" != "10737418240" ]; then
  fail "The default bucket quota must be 10 GiB (10737418240 bytes), one figure for the seed, the drive and the storage service"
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
