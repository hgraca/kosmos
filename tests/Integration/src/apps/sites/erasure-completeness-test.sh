#!/usr/bin/env bash
# Erasure completeness: tester rows are purged by the executor, request files
# are minimised, and the protected-account operator procedure is recorded.

set -euo pipefail

fail() {
  echo "ERASURE COMPLETENESS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating erasure completeness"

SEED="src/scripts/seed-platform.sh"
README="src/apps/seeder/README.md"

for f in "$SEED" "$README"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the executor purges tester sign-ups for login and email"
grep -Fq 'tester_delete_signups()' "$SEED" || fail "missing tester_delete_signups"
grep -Fq 'emails_sql="lower('"'"'${esc_login}'"'"')"' "$SEED" ||
  fail "the executor must delete tester rows for the login, case-insensitively"
grep -Fq 'emails_sql="${emails_sql}, lower('"'"'${esc_item}'"'"')"' "$SEED" ||
  fail "the executor must add every recorded address to the tester purge"
grep -Fq 'SELECT count(*)::text || '"'"'|'"'"' || coalesce(max(u.email), '"'"''"'"') FROM user_entity u JOIN realm r ON r.id = u.realm_id WHERE r.name = '"'"'kosmos'"'"' AND lower(u.username) = lower(' "$SEED" ||
  fail "the executor must check user presence and recovery email inside the kosmos realm"
grep -Fq 'emails_file_path()' "$SEED" ||
  fail "the executor must read the former-address history"
grep -Fq 'the address history for ${login} is malformed or unreadable' "$SEED" ||
  fail "a malformed address history must fail closed"
grep -Fq '"DELETE FROM tester_signups WHERE lower(email) IN (${emails_sql})"' "$SEED" ||
  fail "tester deletion must include historical recovery addresses"
grep -Fq 'recordEmailChange(EMAIL_HISTORY_DIR, session.login, session.email)' src/apps/sites/server.js ||
  fail "the portal must record the previous recovery address on change"
grep -Fq 'emails.js' src/apps/sites/Dockerfile ||
  fail "the sites image must copy emails.js"
grep -Fq '"$(emails_file_path "${deletion_login}")"' "$SEED" ||
  fail "account removal must delete the former-address history"
grep -Fq "/data/emails/<sha256(login)>.json" "$README" ||
  fail "the operator procedure must remove the former-address history"
grep -Fq 'could not read the recovery email for ${login}' "$SEED" ||
  fail "a failed recovery-email lookup must fail closed"
grep -Fq 'refusing to mark erasure complete' "$SEED" ||
  fail "an empty recovery lookup must not complete erasure"
grep -Fq 'has no recovery email; refusing to mark erasure complete' "$SEED" ||
  fail "a live user without an email must fail instead of using old history"
grep -Fq 're-run the `tester_signups` purge once more' "$README" ||
  fail "the runbook must re-purge after deleting the Keycloak user"
grep -Fq 'record_history_email()' "$SEED" ||
  fail "the current recovery address must be retained for retries"
[ "$(grep -c 'tester_delete_signups "${deletion_login}"' "$SEED")" -ge 2 ] ||
  fail "the tester purge must run again after the Keycloak user is deleted"
grep -Fq 'history_addresses' "$SEED" ||
  fail "an empty history must not let erasure complete without the recovery address"
grep -Fq 'emailHashes' src/apps/sites/deletion.js ||
  fail "a deletion request must record hashed addresses at scheduling"
grep -Fq 'emails: knownEmails' src/apps/sites/server.js ||
  fail "the portal must pass login, current and former addresses when scheduling"
grep -Fq 'record.emailHashes' src/apps/sites/server.js ||
  fail "tester sign-ups must be refused for hashed addresses on deletion tombstones"
grep -Fq 'CREATE TABLE IF NOT EXISTS erasure_guard' src/apps/sites/tester.js ||
  fail "the database must carry the erasure guard table"
grep -Fq 'erasure_guard' src/apps/sites/tester.js ||
  fail "tester inserts and claims must check the erasure guard"
grep -Fq 'recordErasureGuard(knownEmails)' src/apps/sites/server.js ||
  fail "scheduling a deletion must write the erasure guard"
grep -Fq 'the deletion guard could not be read' src/apps/sites/server.js ||
  fail "deletion-directory read errors must fail closed"
grep -Fq 'accounts/${encodeURIComponent(session.sub)}/email' src/apps/sites/server.js ||
  fail "deletion scheduling must read the provider's current recovery address"
grep -Fq 'await client.query('"'"'BEGIN'"'"')' src/apps/sites/server.js &&
  grep -Fq 'forgiveErasureGuard(knownEmails)' src/apps/sites/server.js ||
  fail "the erasure guard must be written transactionally and rolled back when scheduling fails"
grep -Fq 'AND NOT (email_hash = ANY($2::text[]))' src/apps/sites/server.js ||
  fail "rollback must keep guard hashes another tombstone still needs"
grep -Fq 'Finish file cleanup for tombstones whose final removal was missed' "$SEED" ||
  fail "missed file cleanup for finalized tombstones must be retried"
finalize_line="$(grep -n 'mark_deletion_done "${deletion_file}"' "$SEED" | head -1 | cut -d: -f1)"
history_rm_line="$(grep -n '^                rm -f "$(acceptance_file_path "${deletion_login}")"' "$SEED" | head -1 | cut -d: -f1)"
[ -n "$finalize_line" ] && [ -n "$history_rm_line" ] && [ "$finalize_line" -lt "$history_rm_line" ] ||
  fail "the address history must be kept until the tombstone is finalized"
if grep -Fq 'tester-purge-lock' src/apps/sites/server.js src/scripts/seed-platform.sh; then
  fail "no filesystem lock is needed once tombstones carry address hashes"
fi
grep -Fq 'addressBeingErased(checked.email)' src/apps/sites/server.js ||
  fail "tester sign-ups must be refused while an address is being erased"
grep -Fq 'its recovery address cannot be changed' src/apps/sites/server.js ||
  fail "the portal must block recovery-address changes while removal is pending"
grep -Fq 'withAccountLock(session.sub || session.login, async () =>' src/apps/sites/server.js ||
  fail "deletion publication must take the account email lock"
grep -Fq 'address listed in the address history' "$README" ||
  fail "the runbook must purge every former address before removing the history"
grep -Fq 'psql -U postgres -d "${KEYCLOAK_POSTGRESQL_DATABASE:-keycloak}" -v ON_ERROR_STOP=1 -tAc' "$SEED" ||
  fail "the recovery-email lookup must stop on a SQL error"
grep -Fq "to_regclass('public.tester_signups') IS NOT NULL" "$SEED" ||
  fail "deletion must tolerate a not-yet-created tester_signups table"
grep -Fq 'KOSMOS_CORE_POSTGRESQL_DATABASE:-kosmos-core' "$SEED" ||
  fail "the executor must use the configured Kosmos Core database name"
grep -Fq 'KEYCLOAK_POSTGRESQL_DATABASE:-keycloak' "$SEED" ||
  fail "the executor must use the configured Keycloak database name"
grep -Fq 'tester_delete_signups "${deletion_login}"' "$SEED" ||
  fail "the deletion pass must call tester_delete_signups"
line_t=$(grep -n 'tester_delete_signups "${deletion_login}"' "$SEED" | head -1 | cut -d: -f1)
line_k=$(grep -n 'keycloak_delete_user "${deletion_login}"' "$SEED" | head -1 | cut -d: -f1)
[ "$line_t" -lt "$line_k" ] ||
  fail "tester deletion must run before the Keycloak user is removed"

echo "      - checking sign-up request minimisation keeps only status metadata"
grep -Fq 'del(.secret, .name, .email, .recovery, .termsVersion, .termsAt)' "$SEED" ||
  fail "the request file must drop personal fields after creation"

echo "      - checking the protected-account operator procedure is documented"
grep -Fq '## Operator deletion for protected accounts' "$README" ||
  fail "seeder README must document the operator deletion procedure"
grep -Fq 'tester_signups' "$README" ||
  fail "the operator procedure must cover tester sign-up rows"
rows_line="$(grep -n 'delete any `tester_signups` rows' "$README" | head -1 | cut -d: -f1)"
delete_line="$(grep -n '5. Delete the Keycloak user' "$README" | head -1 | cut -d: -f1)"
[ -n "$rows_line" ] && [ -n "$delete_line" ] && [ "$rows_line" -lt "$delete_line" ] ||
  fail "the operator procedure must delete tester rows before the Keycloak user"
grep -Fq '30-day window' "$README" ||
  fail "the operator procedure must state the proposed backup retention window"
grep -Fq 'manual operator step' "$README" ||
  fail "the operator procedure must say backup pruning is still manual"
grep -Fq '/data/acceptances/<sha256(login)>.json' "$README" ||
  fail "the operator procedure must remove the terms-acceptance record"
grep -Fq '/data/signup/requests/<login>.json' "$README" ||
  fail "the operator procedure must remove the sign-up request file"

echo "    erasure completeness contract is valid"
