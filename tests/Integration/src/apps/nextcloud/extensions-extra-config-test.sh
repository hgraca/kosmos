#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD EXTENSIONS EXTRA CONFIG TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Nextcloud extensions that need extra configuration"

DOCKERFILE="src/apps/nextcloud/Dockerfile"
CHART="src/apps/nextcloud/k8s/helmchart.yaml"
SEED="src/apps/nextcloud/scripts/seed.sh"

for file in "$DOCKERFILE" "$CHART" "$SEED"; do
  [ -f "$file" ] || fail "missing $file"
done

echo "      - checking the three extensions are baked in from pinned releases"
pins="$(grep -oE '[a-z0-9_]+-v[0-9]+\.[0-9]+\.[0-9]+' "$DOCKERFILE")"
for app in groupfolders-v23.0.3 files_accesscontrol-v6.0.2 previewgenerator-v5.15.0; do
  grep -Fxq "$app" <<<"$pins" ||
    fail "the image must pin ${app}, the Nextcloud 35 release"
  name="${app%-v*}"
  grep -Eq "^[[:space:]]*${name}\) sha=[0-9a-f]{64}" "$DOCKERFILE" ||
    fail "the image must verify ${name} against its sha256 digest"
done
if grep -rEq 'app:install' src/apps/nextcloud; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "      - checking the applications reach an existing instance"
hook="$(awk '/before-starting:/,/extraEnv:/' "$CHART")"
[ -n "$hook" ] || fail "the chart is missing the before-starting hook"
for app in groupfolders files_accesscontrol previewgenerator; do
  grep -Eq "for app in .*${app}" <<<"$hook" ||
    fail "the before-starting hook must copy ${app} onto the instance"
done

echo "      - checking the seed enables the applications and their workflow dependency"
app_seed_loop="$(grep -E '^for app in .*user_oidc' "$SEED")" ||
  fail "the seed must enable the platform's apps"
for app in groupfolders files_accesscontrol previewgenerator workflowengine; do
  grep -Eq "for app in .*${app}" <<<"$app_seed_loop" ||
    fail "the seed must enable ${app} on every apply"
done

echo "      - checking group folders take the platform quota as their default"
grep -Fq 'quotas_file="src/apps/s3-gateway/config/bucket-quotas.json"' "$SEED" ||
  fail "the seed must read the platform quota policy"
grep -Fq "occ config:system:set groupfolders.quota.default --value=\"\$quota_bytes\" --type=integer" "$SEED" ||
  fail "the group folders default quota must match the bucket quota policy"
if grep -Fq 'groupfolders:create' "$SEED"; then
  fail "group folders are admin-managed; the seed must not create one"
fi

echo "      - checking the preview generator uses the cron queue with the minimal sizes"
grep -Fq 'occ background:cron' "$SEED" ||
  fail "the preview generator needs the cron background job mode pinned"
grep -Fq 'occ config:app:set previewgenerator squareSizes --value="64 256"' "$SEED" ||
  fail "square previews are the files and photos sizes"
grep -Fq 'occ config:app:set previewgenerator fillWidthHeightSizes --value="256 4096"' "$SEED" ||
  fail "aspect-ratio previews keep the files and photos sizes"
for size in widthSizes heightSizes coverWidthHeightSizes; do
  grep -Fq "occ config:app:set previewgenerator ${size} --value=\"\"" "$SEED" ||
    fail "the preview generator must skip ${size}"
done
grep -Fq 'occ config:app:set previewgenerator job_disabled --value=false --type=boolean' "$SEED" ||
  fail "the preview background job must stay enabled"
grep -Fq 'occ config:app:set previewgenerator job_max_execution_time --value=300 --type=integer' "$SEED" ||
  fail "the preview background job must keep its five-minute cap"
if grep -Fq 'preview:generate-all' "$SEED"; then
  fail "the seed must not pre-generate previews for every member"
fi

echo "    - Nextcloud extensions extra config is valid"
