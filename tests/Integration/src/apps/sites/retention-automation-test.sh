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
REALM="src/apps/keycloak/config/realm.json"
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
grep -Fq 'for stale_request in "${signup_dir}/requests"/*.json' "$SEED" &&
  grep -Fq 'reservation="${signup_dir}/requests/.slug-${stale_ns}"' "$SEED" &&
  grep -Fq 'stale_email="${stale_email:-$(basename "${stale_request}" .json)}"' "$SEED" &&
  grep -Fq 'reservation_ok=no' "$SEED" &&
  grep -Fq -- '-mmin +$((24 * 60))' "$SEED" ||
  fail "seeder must expire sign-up requests and their matching namespace reservations after 24 hours"
req_line="$(grep -n 'rm -f -- "${stale_request}"' "$SEED" | head -1 | cut -d: -f1)"
res_line="$(grep -n 'rm -f -- "${candidate_reservation}"' "$SEED" | head -1 | cut -d: -f1)"
[ -n "${req_line}" ] && [ -n "${res_line}" ] && [ "${req_line}" -lt "${res_line}" ] ||
  fail "the stale signup request must be removed before its namespace reservation"
grep -Fq 'rm -f -- "${requests}/${login}.json" || return 1' "$SEED" ||
  fail "sign-up cleanup must propagate removal failures"
grep -Fq 'could not remove expired tombstone' "$SEED" ||
  fail "a failed expired-tombstone removal must be visible"
grep -Fq 'could not read stale namespace reservation' "$SEED" ||
  fail "a failed reservation read must keep the request for retry"
grep -Fq 'could not read sign-up reservation ${reservation}' "$SEED" ||
  fail "account-removal reservation read failures must fail cleanup"
grep -Fq 'marker="${requests}/.cleanup-${slug}"' "$SEED" &&
  grep -Fq 'reservation_token' "$SEED" &&
  grep -Fq 'could not record sign-up cleanup marker' "$SEED" ||
  fail "reservation cleanup must keep the ownership token across retries"
grep -Fq 'for stale_reservation in "${signup_dir}/requests"/.slug-*' "$SEED" &&
  grep -Fq 'could not remove abandoned namespace reservation' "$SEED" &&
  grep -Fq 'could not read abandoned namespace reservation' "$SEED" ||
  fail "abandoned namespace reservations must be retried and reported"
grep -Fq 'could not clean up the sign-up request for ${deletion_login}' "$SEED" ||
  fail "account-removal cleanup failures must not abort the seeder"
grep -Fq 'find "${done_file}" -maxdepth 0 -mmin +$((30 * 1440))' "$SEED" &&
  grep -Fq 'keeping the tombstone' "$SEED" ||
  fail "seeder must age out finalized tombstones only after cleanup succeeds"
grep -Fq 'TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core' "$SEED" ||
  fail "the tester sweep must use the configured Talos Cloud Core database"
grep -Fq 'basename "$(dirname "$DEST")"' "$BACKUP" &&
  grep -Fq -- "-name '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z'" "$BACKUP" &&
  grep -Fq '! -path "$DEST"' "$BACKUP" ||
  fail "backup pruning must stay inside backups/, skip DEST and match timestamp runs only"
prune_line="$(grep -n 'backup_retention_days="\${BACKUP_RETENTION_DAYS' "$BACKUP" | head -1 | cut -d: -f1)"
unlock_line="$(grep -n '^lease_lock_cleanup' "$BACKUP" | tail -1 | cut -d: -f1)"
[ -n "$prune_line" ] && [ -n "$unlock_line" ] && [ "$prune_line" -lt "$unlock_line" ] ||
  fail "backup pruning must run while the lease is still held"
grep -Fq 'rm -f "${archive}" "${result_file}" "${request_file}"' "$EXPORT" ||
  fail "export cleanup must remove the request file on TTL"
grep -Fq 'rm -f "${request_file}"' "$EXPORT" &&
  grep -Fq 'TTL applies before validation' "$EXPORT" ||
  fail "export TTL cleanup must also remove malformed request files"
grep -Fq 'could not remove expired export' "$EXPORT" ||
  fail "expired export removal failures must be visible"

echo "    retention automation contract is valid"
