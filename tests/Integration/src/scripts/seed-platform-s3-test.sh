#!/usr/bin/env bash
# The seed hands every realm user the storage the gateway serves: a default
# bucket `<uuid>-default`, a key scoped to it and kept in a Secret, and the
# quota policy applied to the bucket. The gateway has no CLI: the seed calls its
# administration API inside the gateway pod.

set -euo pipefail

fail() {
  echo "SEED-PLATFORM S3 TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the per-user S3 contract in the seed"

SEED="src/scripts/seed-platform.sh"
[ -f "$SEED" ] || fail "Seed script not found: $SEED"

echo "      - checking the storage API is reached through the gateway pod"
grep -Fq 'gateway_admin() {' "$SEED" || fail "Seed must define the gateway administration helper"
grep -Fq 'exec -i deployment/s3-gateway -- node /app/admin-cli.js' "$SEED" ||
  fail "Seed must run the gateway's administration CLI inside its pod"

echo "      - checking the bucket and the key are named after the Keycloak user id"
grep -Fq 'bucket="${namespace}-default"' "$SEED" ||
  fail "Seed must name the default bucket \${namespace}-default"
grep -Fq 'key="${namespace}-default"' "$SEED" ||
  fail "Seed must name the seeded key \${namespace}-default"
grep -Fq '.[] | "\(.username)\t\(.id)"' "$SEED" ||
  fail "Seed must read each realm user's Keycloak id as the namespace"

echo "      - checking the key is created through the gateway and scoped to its bucket"
grep -Fq "gateway_admin CreateKey" "$SEED" || fail "Seed must create the key through the gateway"
grep -Fq "gateway_admin AllowBucketKey" "$SEED" || fail "Seed must grant the key through the gateway"
grep -Fq 'permissions: {read: true, write: true}' "$SEED" ||
  fail "Seed must grant read and write on the default bucket"
grep -Fq 'gateway_admin CreateBucket' "$SEED" || fail "Seed must create the bucket through the gateway"

echo "      - checking the secret keeps the credentials the gateway shows once"
grep -Fq 'secret_name="s3-member-${slug}"' "$SEED" ||
  fail "Seed must store each key in an 's3-member-<slug>' Secret"
for field in access-key-id secret-access-key bucket; do
  grep -Fq -- "--from-literal=${field}=" "$SEED" ||
    fail "Seed must write '$field' into the per-user S3 Secret"
done

echo "      - checking an existing bucket is not recreated on a later run"
grep -Fq 'gateway_bucket_exists "${bucket}"' "$SEED" ||
  fail "Seed must probe the bucket before creating it, so a re-run converges"

echo "      - checking a key is resolved before one is made"
grep -Fq 'grep -qx "${stored_id}" <<<"${key_ids}"' "$SEED" ||
  fail "Seed must check the Secret's id against the ids the gateway knows"
grep -Fq 'gateway_key_secret "${access_key_id}"' "$SEED" ||
  fail "Seed must repair a half-written Secret from the key's own record"
grep -Fq 'names no key of this account' "$SEED" ||
  fail "Seed must fail closed when the account's key cannot be verified"
grep -Fq 'stored_bucket}" != "${bucket}"' "$SEED" ||
  fail "Seed must repair a Secret whose bucket field drifted"
grep -Fq 'refusing to widen its access' "$SEED" ||
  fail "Seed must verify an existing key has no grants outside its default bucket"
grep -Fq 'resolve the duplicate by hand' "$SEED" ||
  fail "Seed must fail closed when the owner key name is duplicated"
if grep -Fq 'named_grants' "$SEED"; then
  fail "Seed must not adopt a key because its name appears on the bucket's grants"
fi
grep -Fq 'already exists (${clashing}) but ${secret_name} does not name it' "$SEED" ||
  fail "Seed must fail closed on a clashing key rather than revoke it by name"

echo "      - checking the endpoint surfaced to users is documented"
grep -Fq 'https://s3.%s' src/scripts/show-credentials.sh ||
  fail "make creds must print the reachable S3 endpoint alongside each per-user key"

echo "      - checking a bucket is never adopted for another account"
grep -Fq 'granted="$(bucket_keys "${bucket}")"' "$SEED" ||
  fail "Seed must verify a bucket's grants before granting on it"
grep -Fq 'refusing to give ${user} a bucket that is not theirs' "$SEED" ||
  fail "Seed must fail loudly when a bucket carries another member's key"
grep -Fq 'refusing to adopt it' "$SEED" ||
  fail "Seed must refuse a bucket that exists without this user's own grant"
grep -Fq 'gateway_admin GetBucketInfo' "$SEED" ||
  fail "Seed must read a bucket's grants from the gateway, not a formatted table"

echo "      - checking every bucket earns the quota policy's default"
QUOTAS="src/apps/s3-gateway/config/bucket-quotas.json"
[ -f "$QUOTAS" ] || fail "Missing the bucket quota policy: $QUOTAS"
[ "$(jq -r '.default.maxSize' "$QUOTAS")" = "10737418240" ] ||
  fail "The default bucket quota must be 10 GiB (10737418240 bytes)"
[ "$(jq -r '.byAccountType | type' "$QUOTAS")" = "object" ] ||
  fail "The quota policy must keep a byAccountType object"
grep -Fq 'quotas_file="src/apps/s3-gateway/config/bucket-quotas.json"' "$SEED" ||
  fail "The seed must read the one quota policy file the gateway enforces"
grep -Fq 'gateway_admin UpdateBucket' "$SEED" ||
  fail "The seed must apply the quota policy to each user's bucket"

echo "      - checking the quota policy reaches the gateway and the storage service"
[ -x src/apps/s3-gateway/scripts/set-config.sh ] ||
  fail "The policy must be published as a ConfigMap: src/apps/s3-gateway/scripts/set-config.sh"
grep -Fq 's3-gateway-bucket-quotas' src/apps/s3-gateway/scripts/set-config.sh ||
  fail "The ConfigMap the gateway and storage service mount must be s3-gateway-bucket-quotas"
grep -Fq 'secret_present_or_fail' "$SEED" ||
  fail "Seed must probe the token Secret before minting a replacement"
grep -Fq 'could not read secret' "$SEED" ||
  fail "Seed must fail closed on a Secret read error, not mint a new token"
grep -Fq 'COPY src/apps/s3-gateway/config/bucket-quotas.json' src/apps/seeder/Dockerfile ||
  fail "The seeder image must carry the quota policy"

echo "    seed-platform S3 contract is valid"
