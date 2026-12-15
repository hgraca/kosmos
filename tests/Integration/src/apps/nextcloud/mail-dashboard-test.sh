#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD MAIL AND DASHBOARD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Nextcloud Mail app and dashboard default"

DOCKERFILE="src/apps/nextcloud/Dockerfile"
CHART="src/apps/nextcloud/k8s/helmchart.yaml"
SEED="src/apps/nextcloud/scripts/seed.sh"
PLATFORM_SEED="src/scripts/seed-platform.sh"
SEEDER_DOCKERFILE="src/apps/seeder/Dockerfile"

echo "      - checking the Mail app is baked in from a pinned release"
docker_loop="$(grep -E '^[[:space:]]*for app in .*eurooffice-v[0-9]' "$DOCKERFILE")" ||
  fail "the apps the release does not ship are unpacked from pinned releases"
grep -Eq -- 'mail-v[0-9]+\.[0-9]+\.[0-9]+( |;)' <<<"$docker_loop" ||
  fail "the Mail app must be baked in from an exact pinned release (mail-vX.Y.Z)"
if grep -rEq 'app:install' src/apps/nextcloud; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "      - checking the app arrives on an existing instance"
hook="$(awk '/before-starting:/,/extraEnv:/' "$CHART")"
grep -Eq 'for app in .*mail' <<<"$hook" ||
  fail "the before-starting hook must copy the Mail app onto the instance"
grep -Fq 'mail' <<<"$(grep -E '^for app in .*; do$' "$SEED")" ||
  fail "the seed must enable the Mail app on every apply"

echo "      - checking the dashboard default is Upcoming events then Mail"
grep -Fq 'occ config:app:set dashboard layout --value=calendar,mail' "$SEED" ||
  fail "the dashboard default must be calendar,mail (events left, mail right)"

echo "      - checking the dev inbox backs a member's Mail account"
grep -Fq '. src/scripts/app-applies.sh' "$PLATFORM_SEED" ||
  fail "the seeder must use the shared app-applies rule to know when smtp4dev runs"
grep -Fq 'smtp4dev_available' "$PLATFORM_SEED" ||
  fail "mail accounts belong to the environments that run smtp4dev"
grep -Fq 'mail:account:create-imap' "$PLATFORM_SEED" ||
  fail "the seeder must create the member's Mail account"
grep -Fq 'smtp4dev 1143 none' "$PLATFORM_SEED" ||
  fail "the Mail account must read smtp4dev's IMAP port without TLS"
grep -Fq 'smtp4dev 1025 none' "$PLATFORM_SEED" ||
  fail "the Mail account must send through smtp4dev's SMTP port without TLS"
grep -Fq 'already has an account' "$PLATFORM_SEED" ||
  fail "the seeder must recognise an existing Mail account as converged"
grep -Fq 'SELECT DISTINCT user_id FROM {$prefix}mail_accounts' "$PLATFORM_SEED" ||
  fail "the seeder must list existing mail accounts in one query, not per member"
grep -Fq 'nextcloud_mail_account_users' "$PLATFORM_SEED" ||
  fail "existing mail accounts must be read once per reconcile"
grep -Fq 'grep -Fxq "${nc_user}" <<<"${nextcloud_mail_users}"' "$PLATFORM_SEED" ||
  fail "the seeder must skip members who already have a Mail account"
grep -Fq 'nc_address="${nc_user}@${KOSMOS_DOMAIN}"' "$PLATFORM_SEED" ||
  fail "the Mail account must use the issued Kosmos address, not the recovery address"
grep -Fq 'app-applies.sh /app/src/scripts/app-applies.sh' "$SEEDER_DOCKERFILE" ||
  fail "the seeder image must carry the shared app-applies rule"

echo "    - Nextcloud Mail app and dashboard default are valid"
