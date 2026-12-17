#!/usr/bin/env bash
# shellcheck disable=SC2016  # seed variables are matched literally
# The first-run wizard is Nextcloud's onboarding splash; the platform disables
# it on every apply so a member meets the drive, not Nextcloud's welcome modal.

set -euo pipefail

fail() {
  echo "NEXTCLOUD FIRST-RUN WIZARD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the first-run wizard is disabled"

SEED="src/apps/nextcloud/scripts/seed.sh"

grep -Fq 'app_enabled firstrunwizard' "$SEED" ||
  fail "the seed must check whether firstrunwizard is enabled"
grep -Fq 'occ app:disable firstrunwizard' "$SEED" ||
  fail "the seed must disable the first-run wizard on every apply"

seed_loop="$(grep -E '^[[:space:]]*for app in .*\$THEME_APP.*; do$' "$SEED" || true)"
[ -n "$seed_loop" ] || fail "the seed must keep its enable loop"
if grep -Fq 'firstrunwizard' <<<"$(sed -E 's/^[[:space:]]*for app in (.*); do[[:space:]]*$/\1/' <<<"$seed_loop")"; then
  fail "the seed must not enable the first-run wizard"
fi

echo "    - the first-run wizard is disabled"
