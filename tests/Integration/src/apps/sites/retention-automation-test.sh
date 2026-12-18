#!/usr/bin/env bash
# Retention automation: backup prune, Keycloak events expiry, tester/sign-up
# sweeps and export request cleanup are enforced in code.

set -euo pipefail

fail() {
  echo "RETENTION AUTOMATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating retention automation"

BACKUP="src/scripts/backup.sh"
REALM="src/apps/keycloak/config/kosmos-realm.json"
BOOTSTRAP="src/apps/keycloak/scripts/bootstrap.sh"
EXPORT="src/scripts/export-accounts.sh"
SEED="src/scripts/seed-platform.sh"

for f in "$BACKUP" "$REALM" "$BOOTSTRAP" "$EXPORT" "$SEED"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking backup retention runs on every backup"
grep -Fq 'BACKUP_RETENTION_DAYS' "$BACKUP" ||
  fail "backup must carry a retention window"
grep -Fq 'find "$(dirname "$DEST")"' "$BACKUP" ||
  fail "backup must prune older backup directories"
grep -Fq '30' "$BACKUP" || fail "backup retention must default to 30 days"

echo "      - checking Keycloak events expire after 90 days"
grep -Fq '"eventsExpiration": 7776000' "$REALM" ||
  fail "realm template must set eventsExpiration to 90 days in seconds"
grep -Fq 'eventsExpiration=7776000' "$BOOTSTRAP" ||
  fail "bootstrap must apply eventsExpiration to the existing realm"

echo "      - checking the scheduled sweeps"
grep -Fq "interval '12 months'" "$SEED" ||
  fail "seeder must purge tester_signups older than 12 months"
grep -Fq 'requests" -maxdepth 1 -type f -mmin +$((24 * 60))' "$SEED" ||
  fail "seeder must sweep sign-up requests older than 24 hours"
grep -Fq -- '-mmin +$((30 * 1440)) -delete' "$SEED" ||
  fail "seeder must sweep deletion tombstones older than 30 days"
grep -Fq 'rm -f "${archive}" "${result_file}" "${request_file}"' "$EXPORT" ||
  fail "export cleanup must remove the request file on TTL"

echo "    retention automation contract is valid"
