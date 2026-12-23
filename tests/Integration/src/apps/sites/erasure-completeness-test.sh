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
grep -Fq 'SELECT count(*)::text || '"'"'|'"'"' || coalesce(max(u.email), '"'"''"'"') FROM user_entity u JOIN realm r ON r.id = u.realm_id WHERE r.name = '"'"'${REALM}'"'"' AND lower(u.username) = lower(' "$SEED" ||
  fail "the executor must check user presence and recovery email inside the talos-cloud realm"
grep -Fq 'emails_file_path()' "$SEED" ||
  fail "the executor must read the former-address history"
grep -Fq 'the address history for ${login} is malformed or unreadable' "$SEED" ||
  fail "a malformed address history must fail closed"
grep -Fq '"BEGIN; LOCK TABLE tester_signups IN EXCLUSIVE MODE; DELETE FROM tester_signups WHERE lower(email) IN (${emails_sql}); COMMIT;"' "$SEED" ||
  fail "tester deletion must lock the table so in-flight inserts cannot survive"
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
grep -Fq "record.status !== 'protected'" src/apps/sites/server.js ||
  fail "tester sign-ups must also be refused for protected manual records"
grep -Fq 'CREATE TABLE IF NOT EXISTS erasure_guard' src/apps/sites/tester.js ||
  fail "the database must carry the erasure guard table"
grep -Fq 'erasure_guard' src/apps/sites/tester.js ||
  fail "tester inserts and claims must check the erasure guard"
grep -Fq 'recordErasureGuard(knownEmails, client)' src/apps/sites/server.js ||
  fail "scheduling a deletion must write the erasure guard"
grep -Fq 'the deletion guard could not be read' src/apps/sites/server.js ||
  fail "deletion-directory read errors must fail closed"
grep -Fq 'accounts/${encodeURIComponent(session.sub)}/email' src/apps/sites/server.js ||
  fail "deletion scheduling must read the provider's current recovery address"
grep -Fq 'await client.query('"'"'BEGIN'"'"')' src/apps/sites/server.js &&
  grep -Fq 'forgiveErasureGuard(knownEmails, client)' src/apps/sites/server.js ||
  fail "the erasure guard must be written transactionally and rolled back when scheduling fails"
grep -Fq 'AND NOT (email_hash = ANY($2::text[]))' src/apps/sites/server.js ||
  fail "rollback must keep guard hashes another tombstone still needs"
grep -Fq 'Finish file cleanup for tombstones whose final removal was missed' "$SEED" ||
  fail "missed file cleanup for finalized tombstones must be retried"
tombstone_block="$(awk '/^mark_deletion_done\(\)/,/^}/' "$SEED")"
grep -Fq 'address_hashes_json "$2"' <<<"${tombstone_block}" &&
  grep -Fq 'emailHashes: (($h + $extra) | unique)' <<<"${tombstone_block}" ||
  fail "the finalized tombstone must keep the canonical login and history hashes"
grep -Fq 'canonical_email_hash()' "$SEED" &&
  grep -Fq "tr '[:upper:]' '[:lower:]'" "$SEED" ||
  fail "the seeder must normalise addresses before hashing"
grep -Fq 'update(record.login.trim().toLowerCase())' src/apps/sites/server.js ||
  fail "guard forgiveness must preserve a legacy pending record's login hash"
[ "$(grep -Fc 'emailHashes: (($h + $extra) | unique)' "$SEED")" -ge 2 ] ||
  fail "tombstone migration must also keep the canonical address hashes"
grep -Fq 'ON CONFLICT (email_hash) DO UPDATE SET created_at = now()' src/apps/sites/server.js &&
  grep -Fq 'ON CONFLICT (email_hash) DO UPDATE SET created_at = now()' src/scripts/guard-erasure.sh ||
  fail "erasure guard publication must refresh created_at on reuse"
grep -Fq 'withDeletionGuardLock' src/apps/sites/server.js &&
  grep -Fq "pg_try_advisory_lock(hashtext('talos-cloud:deletion')::bigint)" src/apps/sites/server.js &&
  grep -Fq 'recordErasureGuard(knownEmails, client)' src/apps/sites/server.js &&
  grep -Fq 'forgiveErasureGuard(knownEmails, client)' src/apps/sites/server.js &&
  grep -Fq 'acquire_deletion_lock' "$SEED" &&
  grep -Fq "pg_advisory_lock(hashtext('talos-cloud:deletion')::bigint)" "$SEED" &&
  grep -Fq "printf '%s\\n'" "$SEED" &&
  grep -Fq "'\\echo DEVLOCK_ACQUIRED'" "$SEED" &&
  grep -Fq 'release_deletion_lock' "$SEED" &&
  grep -Fq "pg_advisory_lock(hashtext('talos-cloud:deletion')::bigint)" src/scripts/guard-erasure.sh &&
  grep -Fq 'lock_start || fail "could not acquire the deletion lock"' src/scripts/guard-erasure.sh ||
  fail "guard publication, forgiveness and seeder passes must share the advisory lock"
grep -Fq 'chown --reference="${deletion_dir}"' src/scripts/guard-erasure.sh &&
  ! grep -Fq 'chmod 700 "${deletion_dir}"' src/scripts/guard-erasure.sh ||
  fail "the guard helper must preserve the shared deletion volume permissions"
grep -Fq 'refusing to remove the realm-declared account' "$SEED" &&
  [ "$(grep -Fc 'deletion_blocked="${deletion_blocked}${deletion_login}"' "$SEED")" -ge 3 ] ||
  fail "refused protected accounts must be blocked from same-pass recreation"
grep -Fq 'address_hashes_json "${guard_plain_login}"' "$SEED" ||
  fail "orphan guard reconciliation must protect pending legacy addresses"
if grep -Fq '.login' <<<"${tombstone_block}" || grep -Fq '.slug,' <<<"${tombstone_block}"; then
  fail "a deleted tombstone must carry no plain login or slug"
fi
grep -Fq 'DELETE FROM erasure_guard WHERE created_at < now() - interval '"'"'1 hour'"'"' AND NOT (email_hash = ANY(ARRAY[' "$SEED" &&
  grep -Fq 'keeping erasure guards' "$SEED" ||
  fail "the seeder must reclaim orphaned erasure guards without dropping referenced hashes"
grep -Fq 'could not migrate tombstone' "$SEED" &&
  grep -Fq 'could not migrate failed record' "$SEED" &&
  grep -Fq 'has("login") or has("slug")' "$SEED" ||
  fail "legacy unhashed deletion records must be migrated and minimised"
grep -Fq 'could not identify ${done_status} deletion record' "$SEED" ||
  fail "unidentifiable deletion records must be kept with a warning"
finalize_line="$(grep -n 'mark_deletion_done "${deletion_file}"' "$SEED" | head -1 | cut -d: -f1)"
cleanup_line="$(grep -n 'cleanup_signup_request "${deletion_login}" "${deletion_slug}"' "$SEED" | head -1 | cut -d: -f1)"
[ -n "${finalize_line}" ] && [ -n "${cleanup_line}" ] && [ "${finalize_line}" -lt "${cleanup_line}" ] ||
  fail "the sign-up request must stay held until the tombstone is durable"
grep -Fq 'grep -Fxiq -- "${d_user}" <<<"${deletion_blocked}"' "$SEED" ||
  fail "deletion_blocked lookup must be case-insensitive"
[ "$(grep -Fc 'if (!CORE_DB_ON)' src/apps/sites/server.js)" -ge 2 ] ||
  fail "account removal must fail closed when the core database is disabled"
prepare_line="$(grep -n 'prepare_signup_cleanup "${deletion_login}" "${deletion_slug}"' "$SEED" | head -1 | cut -d: -f1)"
[ -n "${prepare_line}" ] && [ -n "${finalize_line}" ] && [ "${prepare_line}" -lt "${finalize_line}" ] ||
  fail "sign-up cleanup must be prepared before tombstone finalization"
grep -Fq 'for cleanup_marker in "${signup_dir}/requests"/.cleanup-*' "$SEED" &&
  grep -Fq 'cleanup_pending' "$SEED" ||
  fail "interrupted sign-up cleanup must be retried from its marker"
grep -Fq '(.emailHashes | type) == "array" and (.emailHashes | length) > 0' "$SEED" &&
  grep -Fq '.status // empty' "$SEED" ||
  fail "the guard sweep must fail closed on incomplete deletion records"
grep -Fq 'abandoned_reservation="${stale_reservation}.abandoned.$$"' "$SEED" &&
  grep -Fq 'mv -- "${stale_reservation}" "${abandoned_reservation}"' "$SEED" ||
  fail "the abandoned-reservation sweep must move the inspected slot atomically"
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
grep -Fq 'every address listed in' "$README" &&
  grep -Fq 'address history' "$README" ||
  fail "the runbook must purge every former address before removing the history"
grep -Fq 'psql -U postgres -d "${KEYCLOAK_POSTGRESQL_DATABASE:-keycloak}" -v ON_ERROR_STOP=1 -tAc' "$SEED" ||
  fail "the recovery-email lookup must stop on a SQL error"
grep -Fq "to_regclass('public.tester_signups') IS NOT NULL" "$SEED" ||
  fail "deletion must tolerate a not-yet-created tester_signups table"
grep -Fq 'TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core' "$SEED" ||
  fail "the executor must use the configured Talos Cloud Core database name"
grep -Fq 'KEYCLOAK_POSTGRESQL_DATABASE:-keycloak' "$SEED" ||
  fail "the executor must use the configured Keycloak database name"
if grep -Fq 'SEED_TOMBSTONE' "$SEED" || grep -Fq '${deletion_dir}/${d_slug}.json' "$SEED"; then
  fail "declared-user re-creation must not depend on an expiring tombstone"
fi
grep -Fq 'SEED_DELETION_BLOCKED' "$SEED" ||
  fail "an incomplete declared-user removal must not be recreated mid-pass"
grep -Fq '.declared' "$SEED" || fail "the seeder must publish the declared accounts"
grep -Fq 'refusing to remove the realm-declared account' "$SEED" ||
  fail "the seeder must refuse realm-declared accounts"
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
delete_line="$(grep -n '6. Delete the Keycloak user' "$README" | head -1 | cut -d: -f1)"
[ -n "$rows_line" ] && [ -n "$delete_line" ] && [ "$rows_line" -lt "$delete_line" ] ||
  fail "the operator procedure must delete tester rows before the Keycloak user"
grep -Fq '30-day window' "$README" ||
  fail "the operator procedure must state the backup retention window"
grep -Fq 'automatic prune on every `make backup`' "$README" ||
  fail "the operator procedure must state that backup pruning is automatic"
grep -Fq 'guard-erasure.sh' "$README" &&
  grep -Fq 'guard-erasure.sh complete' "$README" ||
  fail "the operator procedure must publish and complete the erasure guard"
guard_step="$(grep -n 'guard-erasure.sh <login>' "$README" | head -1 | cut -d: -f1)"
decl_step="$(grep -n 'Remove the declaration' "$README" | head -1 | cut -d: -f1)"
[ -n "${guard_step}" ] && [ -n "${decl_step}" ] && [ "${guard_step}" -lt "${decl_step}" ] ||
  fail "the erasure guard must be published before removing the declaration"
grep -Fq 'deletionProtected(dir, slug)' src/apps/sites/server.js &&
  grep -Fq "reason: 'protected'" src/apps/sites/server.js &&
  grep -Fq 'deletionProtected(dir, slug)' src/apps/sites/server.js &&
  grep -Fq "reason: 'protected'" src/apps/sites/server.js &&
  grep -Fq 'protected manual deletion exists for' "$SEED" &&
  grep -Fq 'protected_slug_hashes=' "$SEED" &&
  grep -Fq 'invalid protected deletion record' "$SEED" ||
  fail "protected manual records must block portal and seeder deletion"
grep -Fq 'malformed deletion record; keeping erasure guards' src/apps/sites/server.js &&
  grep -Fq 'could not read a deletion record; keeping erasure guards' src/apps/sites/server.js ||
  fail "unreadable deletion records must keep erasure guards"
grep -Fq 'malformed address history line for ${login}' "$SEED" &&
  grep -Fq 'DELETION_STATUSES' src/apps/sites/deletion.js ||
  fail "malformed history lines and deletion records must fail closed"
grep -Fq 'unreadable deletion record' src/apps/sites/server.js &&
  grep -Fq 'malformed deletion record' src/apps/sites/server.js &&
  grep -Fq 'incomplete deletion record' src/apps/sites/server.js ||
  fail "tester sign-ups must fail closed on unreadable deletion records"
grep -Fq 'protected_login_hashes' "$SEED" &&
  grep -Fq 'ascii_downcase' "$SEED" ||
  fail "protected and blocked accounts must be excluded case-insensitively"
protected_line="$(grep -n '^protected_login_hashes=' "$SEED" | head -1 | cut -d: -f1)"
release_line="$(grep -n '^    release_deletion_lock$' "$SEED" | head -1 | cut -d: -f1)"
[ -n "${protected_line}" ] && [ -n "${release_line}" ] && [ "${protected_line}" -lt "${release_line}" ] ||
  fail "the deletion lock must cover protected-record snapshot and provisioning"
[ "$(grep -Fc 'withDeletionGuardLock' src/apps/sites/server.js)" -ge 3 ] ||
  fail "recovery-email updates must share the deletion lock"
grep -Fq 'return deletionProtected(DELETION_DIR, slug);' src/apps/sites/server.js &&
  grep -Fq 'deletionProtected(DELETION_DIR, slugFor(session.login))' src/apps/sites/server.js ||
  fail "protected manual records must block portal writes"
grep -Fq 'status: "protected"' "$README" ||
  fail "the operator procedure must keep the protected state until completion"
grep -Fq 'talos-cloud-core.erasure_guard' "$README" ||
  fail "the operator procedure must record the erasure_guard table"
guard_line="$(grep -n 'guard-erasure.sh' "$README" | head -1 | cut -d: -f1)"
purge_line="$(grep -n 'delete any `tester_signups` rows' "$README" | head -1 | cut -d: -f1)"
[ -n "${guard_line}" ] && [ -n "${purge_line}" ] && [ "${guard_line}" -lt "${purge_line}" ] ||
  fail "the erasure guard must be published before the manual tester purge"
grep -Fq '/data/acceptances/<sha256(login)>.json' "$README" ||
  fail "the operator procedure must remove the terms-acceptance record"
grep -Fq '/data/signup/requests/<login>.json' "$README" ||
  fail "the operator procedure must remove the sign-up request file"

cleanup_guard() {
  rm -f "${stub_bin}/kubectl" "${scratch_guard}/kubectl.log" 2>/dev/null || true
  rm -f "${scratch_guard}/deletions"/*.json 2>/dev/null || true
  rmdir "${scratch_guard}/deletions" "${scratch_guard}" "${stub_bin}" 2>/dev/null || true
}

echo "      - checking the operator erasure guard helper"
scratch_guard="$(mktemp -d)"
stub_bin="$(mktemp -d)"
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' 'printf "%s\n" "$*" >> "'"${scratch_guard}"'/kubectl.log"'
  printf '%s\n' 'case "$*" in'
  printf '%s\n' '  *-qAt*)'
  printf '%s\n' '    while IFS= read -r line; do'
  printf '%s\n' '      case "$line" in *GUARDLOCK*) echo GUARDLOCK ;; esac'
  printf '%s\n' '    done ;;'
  printf '%s\n' '  *to_regclass*public.tester_signups*) echo t ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'exit 0'
} > "${stub_bin}/kubectl"
chmod +x "${stub_bin}/kubectl"
guard_login_hash="$(printf '%s' 'user1@talos-cloud.local' | sha256sum | cut -d' ' -f1)"
guard_slug_hash="$(printf '%s' 'user1' | sha256sum | cut -d' ' -f1)"
mkdir -p "${scratch_guard}/deletions"
printf '{"status":"pending","slug":"user1","slugHash":"%s"}' "${guard_slug_hash}" \
    > "${scratch_guard}/deletions/${guard_slug_hash}.pending.json"
if PATH="${stub_bin}:${PATH}" DELETION_DIR="${scratch_guard}/deletions" TALOS_CLOUD_NAMESPACE=talos-cloud \
    bash src/scripts/guard-erasure.sh user1@talos-cloud.local user1 user1@talos-cloud.local recovery@example.com >/dev/null 2>&1; then
  cleanup_guard
  fail "guard-erasure.sh must refuse while a pending self-service deletion exists"
fi
rm -f "${scratch_guard}/deletions/${guard_slug_hash}.pending.json"
if ! PATH="${stub_bin}:${PATH}" DELETION_DIR="${scratch_guard}/deletions" TALOS_CLOUD_NAMESPACE=talos-cloud \
    bash src/scripts/guard-erasure.sh user1@talos-cloud.local user1 user1@talos-cloud.local recovery@example.com >/dev/null; then
  cleanup_guard
  fail "guard-erasure.sh must publish the tombstone and guard rows"
fi
guard_file="$(ls "${scratch_guard}/deletions"/*.json 2>/dev/null | head -1)"
if [ -z "${guard_file}" ] || ! basename "${guard_file}" | grep -Eq "^${guard_slug_hash}\.[0-9a-f]{16}\.json$"; then
  cleanup_guard
  fail "the guard helper must name the tombstone with the hashed slug"
fi
jq -e --arg lh "${guard_login_hash}" '.status == "protected" and .slugHash != "" and .loginHash == $lh and (.emailHashes | index($lh) != null) and (has("login") | not) and (has("slug") | not)' "${guard_file}" >/dev/null || {
  cleanup_guard
  fail "the guard helper must write a minimised protected tombstone without plain login or slug"
}
grep -Fq 'erasure_guard' "${scratch_guard}/kubectl.log" && grep -Fq "${guard_login_hash}" "${scratch_guard}/kubectl.log" || {
  cleanup_guard
  fail "the guard helper must insert the address hashes into erasure_guard"
}
if ! PATH="${stub_bin}:${PATH}" DELETION_DIR="${scratch_guard}/deletions" TALOS_CLOUD_NAMESPACE=talos-cloud \
    bash src/scripts/guard-erasure.sh complete "${guard_file}" >/dev/null; then
  cleanup_guard
  fail "guard-erasure.sh complete must finalize the protected tombstone"
fi
grep -Fq 'LOCK TABLE tester_signups IN EXCLUSIVE MODE' src/scripts/guard-erasure.sh &&
  grep -Fq 'guard-erasure.sh purge' src/apps/seeder/README.md ||
  fail "the manual purge must use the exclusive tester_signups table lock"
if ! PATH="${stub_bin}:${PATH}" DELETION_DIR="${scratch_guard}/deletions" TALOS_CLOUD_NAMESPACE=talos-cloud \
    bash src/scripts/guard-erasure.sh purge 'User1@Talos-Cloud.Local' recovery@example.com >/dev/null; then
  cleanup_guard
  fail "guard-erasure.sh purge must delete tester rows under the table lock"
fi
grep -Fq 'LOCK TABLE tester_signups IN EXCLUSIVE MODE' "${scratch_guard}/kubectl.log" &&
  grep -Fq "'user1@talos-cloud.local'" "${scratch_guard}/kubectl.log" &&
  grep -Fq "'recovery@example.com'" "${scratch_guard}/kubectl.log" || {
  cleanup_guard
  fail "the manual purge must lock tester_signups and normalise addresses"
}
jq -e '.status == "deleted" and (.deletedAt | type == "number") and .slugHash != "" and (.emailHashes | length > 0)' "${guard_file}" >/dev/null || {
  cleanup_guard
  fail "the completed tombstone must start the deletion retention clock"
}
cleanup_guard

echo "    erasure completeness contract is valid"
