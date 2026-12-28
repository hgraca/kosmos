#!/usr/bin/env bash
# A member's own files are the member's Garage bucket: the seed provisions the
# Nextcloud account, attaches an external storage mount at the drive root using
# the seeded key, and the quota policy drives both Garage and Nextcloud.

set -euo pipefail

fail() {
  echo "NEXTCLOUD MEMBER STORAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the drive's Garage backing"

SEED="src/scripts/seed-platform.sh"
NC_SEED="src/apps/nextcloud/scripts/seed.sh"
QUOTAS="src/apps/s3-gateway/config/bucket-quotas.json"
for f in "$SEED" "$NC_SEED" "$QUOTAS"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the external storage app is enabled"
grep -Fq 'files_external' "$NC_SEED" ||
  fail "the seed must enable files_external on every apply"
apps_loop="$(grep -E '^for app in .*; do$' "$NC_SEED" | grep -F 'user_oidc' || true)"
grep -Fq 'files_external' <<<"$apps_loop" ||
  fail "files_external must be in the app enablement loop"
grep -Fq 'allow_user_mounting --type=boolean --value=false' "$NC_SEED" ||
  fail "personal external mounts must be pinned off, not left to a vendor default"
grep -Fq 'user_mounting_backends --type=string --value=""' "$NC_SEED" ||
  fail "no personal mounting backends may be offered"

echo "      - checking one quota policy drives both sides"
[ "$(jq -r '.default.maxSize' "$QUOTAS")" = "10737418240" ] ||
  fail "the bucket quota policy must declare 10 GiB (10737418240 bytes)"
grep -Fq 'quotas_file="src/apps/s3-gateway/config/bucket-quotas.json"' "$NC_SEED" ||
  fail "Nextcloud's default quota must come from the same policy file the gateway enforces"
grep -Fq 'default_quota --value="$quota_bytes"' "$NC_SEED" ||
  fail "the seed must set Nextcloud's default_quota from the policy value"
if grep -qE 'default_quota --value="10 GB"' "$NC_SEED"; then
  fail "the default quota must not be hardcoded; it lives in the quota policy"
fi

echo "      - checking the seeder pre-provisions the account through user_oidc"
grep -Fq 'user_oidc:providers --output=json' "$SEED" ||
  fail "the seeder must resolve the talos-cloud provider's numeric id"
grep -Fq '/ocs/v2.php/apps/user_oidc/api/v1/user' "$SEED" ||
  fail "the seeder must call user_oidc's provisioning API"
grep -Fq 'OCS-APIRequest: true' "$SEED" ||
  fail "the OCS request needs its API request header"
grep -Fq 'providerId' "$SEED" && grep -Fq 'userId' "$SEED" ||
  fail "provisioning must name the provider and the user"
grep -Fq 'quota' "$SEED" ||
  fail "provisioning must set the user's quota from the policy"
grep -Fq -- '--arg quota "${quota_bytes}"' "$SEED" ||
  fail "provisioning must take the quota value from the policy file"
grep -Fq 'nextcloud-credentials' "$SEED" ||
  fail "provisioning authenticates as the instance's admin from its Secret"
if grep -Fq '/tmp/talos-cloud-ocs-auth' "$SEED"; then
  fail "the admin password must not be staged in a pod file"
fi
grep -Fq 'explode("\n", $raw, 3)' "$SEED" ||
  fail "admin credentials and payload must arrive on the PHP process's stdin"
if grep -Fq -- '--arg adminPass' "$SEED"; then
  fail "the admin password must never be passed to jq arguments"
fi
grep -Fq 'Host: nextcloud' "$SEED" ||
  fail "the in-pod OCS call must use a trusted Host name"
grep -Fq -- '-c nextcloud deployment/nextcloud' "$SEED" ||
  fail "the drive pod runs two containers; every exec must name the app container"

echo "      - checking the mount reuses the seeded bucket and key"
grep -Fq 'bucket="${namespace}-default"' "$SEED" ||
  fail "the mount bucket is the member's default <uuid>-default bucket"
grep -Fq 'secret_value "s3-member-${slug}" access-key-id' "$SEED" ||
  fail "the mount must reuse the seeded access key id"
grep -Fq 'secret_value "s3-member-${slug}" secret-access-key' "$SEED" ||
  fail "the mount must reuse the seeded secret access key"
nc_section="$(awk '/Nextcloud accounts, their Garage-backed drive and the dev inbox/{found=1} found' "$SEED")"
if grep -Fq 'CreateKey' <<<"$nc_section" || grep -Fq 'key create' <<<"$nc_section"; then
  fail "the drive must reuse the seeded key rather than minting another"
fi
if grep -Fq -- '--arg secret' <<<"$nc_section" || grep -Fq -- '--arg key' <<<"$nc_section"; then
  fail "the mount credentials must not be passed through jq arguments"
fi
grep -Fq 'configuration.secret // ""' <<<"$nc_section" ||
  fail "the mount secret must be compared in the shell, not jq argv"

echo "      - checking the mount is external storage at the drive root"
grep -Fq 'files_external:create / amazons3 amazons3::accesskey' "$SEED" ||
  fail "the mount must be an Amazon S3 external storage with static credentials at /"
for cfg in \
  '--config bucket=' \
  '--config hostname=s3-gateway' \
  '--config port=9000' \
  '--config region=talos-cloud' \
  '--config use_ssl=false' \
  '--config use_path_style=true' \
  '--config legacy_auth=false'; do
  grep -Fq -- "$cfg" "$SEED" || fail "the mount is missing $cfg"
done
if grep -Fq -- '--config key=' "$SEED" || grep -Fq -- '--config secret=' "$SEED"; then
  fail "member credentials must never appear on occ's argv"
fi
grep -Fq 'files_external:config "${id}" "${config_key}" "${tmp}" --value-from-file' "$SEED" ||
  fail "credentials must reach the mount from a file, not argv"
grep -Fq 'nextcloud_set_mount_value "${id}" key "${access_key}"' "$SEED" ||
  fail "the seeded access key id must be written from stdin"
grep -Fq 'nextcloud_set_mount_value "${id}" secret "${secret_key}"' "$SEED" ||
  fail "the seeded secret access key must be written from stdin"
grep -Fq 'EXIT INT TERM' "$SEED" ||
  fail "the temporary credential file must be removed on exit or signal"
grep -Fq 'nextcloud_clear_mount_temps' "$SEED" ||
  fail "a stale credential temp file from a killed run must be cleared"
grep -Fq -- '--applicable-user' "$SEED" ||
  fail "the mount must be attached to that member only"
grep -Fq '(.applicable_users // []) | length == 0' "$SEED" ||
  fail "the mount guard must catch global and group mounts at /"
grep -Fq 'select(.type == "admin")' "$SEED" ||
  fail "only system mounts may be reconciled as the platform drive"

echo "      - checking the mount stays idempotent and working"
grep -Fq 'files_external:list --output=json --show-password --all' "$SEED" ||
  fail "the seeder must reconcile against every existing mount"
grep -Fq 'files_external:config "${id}"' "$SEED" ||
  fail "a drifted mount must be updated in place"
grep -Fq 'files_external:verify "${id}"' "$SEED" ||
  fail "a configured mount is not a working mount; the seeder verifies it"
grep -Fq 'enable_sharing true' "$SEED" ||
  fail "sharing is part of the drive, so the mount must enable it"
grep -Fq 'filesystem_check_changes 1' "$SEED" ||
  fail "direct S3 changes must be seen on the next access"
grep -Fq 'will retry next run' "$SEED" ||
  fail "a failed Nextcloud step must be logged and retried, not abort the seed"

echo "      - checking existing accounts are not re-provisioned every minute"
# user_oidc's provisioning API copies the skeleton over existing files, so the
# reconcile must call it only while the account is missing — never on every pass.
grep -Fq 'user:list --output=json --limit=0' "$SEED" ||
  fail "the seeder must read every Nextcloud account, not the first page"
grep -Fq 'if [ "${account_exists}" = no ]; then' "$SEED" ||
  fail "provisioning must be gated on the account being missing"
grep -Fq 'nextcloud_occ user:info "${nc_user}"' "$SEED" ||
  fail "provisioning must recheck the account immediately before the API call"
[ "$(grep -c 'nextcloud_provision_user "${payload}"' "$SEED")" -eq 1 ] ||
  fail "the provisioning API must have one call site, only for a missing account"

echo "      - checking the skeleton is seeded once, without overwriting user files"
grep -Fq 'if [ "${NEXTCLOUD_SKELETON_PENDING}" = yes ]; then' "$SEED" ||
  fail "skeleton seeding must be gated on the mount's marker"
grep -Fq 'nextcloud_seed_skeleton "${nc_user}"' "$SEED" ||
  fail "missing skeleton files must be seeded into the bucket"
grep -Fq 'files:scan --path=' "$SEED" ||
  fail "the bucket must be scanned before deciding a skeleton file is missing"
grep -Fq 'files:put' "$SEED" ||
  fail "a missing skeleton file must be written through Nextcloud's own file API"
grep -Fq 'talos_cloud_skeleton_seeded' "$SEED" ||
  fail "the seeded state must be recorded on the mount so edits are left alone"

echo "    - the drive's Garage backing is valid"
