#!/usr/bin/env bash
# Removing an account from the account page: the dialog, the request the portal
# leaves for the seeder, and the seeder's one-time removal across every service.

set -euo pipefail

fail() {
  echo "ACCOUNT DELETION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the account removal contract"

PAGE="src/apps/sites/platform/src/pages/account.astro"
DIALOG="src/design-system/components/molecules/ConfirmDialog/ConfirmDialog.astro"
DIALOG_INDEX="src/design-system/components/molecules/ConfirmDialog/index.ts"
BUTTON="src/design-system/components/atoms/Button/Button.astro"
DELETION="src/apps/sites/deletion.js"
SERVER="src/apps/sites/server.js"
SEED="src/scripts/seed-platform.sh"
SITES="src/apps/sites/k8s/sites.yaml"
CRONJOB="src/apps/seeder/k8s/cronjob.yaml"
RBAC="src/apps/seeder/k8s/rbac.yaml"
DOCKERFILE="src/apps/seeder/Dockerfile"
SITES_README="src/apps/sites/README.md"
NEXTCLOUD_README="src/apps/nextcloud/README.md"

for f in "$PAGE" "$DIALOG" "$DIALOG_INDEX" "$BUTTON" "$DELETION" "$SERVER" "$SEED" \
  "$SITES" "$CRONJOB" "$RBAC" "$DOCKERFILE" "$SITES_README" "$NEXTCLOUD_README"; do
  [ -f "$f" ] || fail "missing $f"
done
for f in "$DELETION" "$SERVER"; do node --check "$f" || fail "$f does not parse"; done

echo "      - checking the account page ends with the removal control"
if ! grep -Fq 'molecules/ConfirmDialog' "$PAGE"; then
  fail "the account page must use the design system's confirm dialog"
fi
if ! grep -Fq 'data-remove-account' "$PAGE"; then
  fail "the account page must offer a control to remove the account"
fi
if ! grep -Fq 'data-removal-card' "$PAGE"; then
  fail "the removal control must sit in its own card on the account page"
fi
if ! grep -Fq 'delete my account' "$PAGE"; then
  fail "the dialog must ask the member to type delete my account"
fi
if ! grep -Fq "'/account/deletion'" "$PAGE"; then
  fail "the page must post the request to the portal, never to a provider"
fi
if ! grep -Fq 'showModal()' "$PAGE"; then
  fail "the removal control must open the dialog as a modal popup"
fi
if ! grep -Fq '24 hours' "$PAGE"; then
  fail "the page must say the account is removed after 24 hours"
fi
if ! grep -Fq 'data-removal-note' "$PAGE"; then
  fail "the page must show the scheduled removal information"
fi

echo "      - checking the dialog is a design-system component"
if ! grep -Fq '<dialog' "$DIALOG"; then
  fail "the popup must be a native modal dialog"
fi
if ! grep -Fq 'aria-labelledby' "$DIALOG"; then
  fail "the dialog must be labelled by its heading"
fi
if ! grep -Fq 'data-confirm-phrase' "$DIALOG"; then
  fail "the dialog must carry a field for the confirmation phrase"
fi
if ! grep -Fq 'data-confirm-submit' "$DIALOG"; then
  fail "the dialog must carry a confirm button"
fi
if ! grep -Fq 'data-confirm-cancel' "$DIALOG"; then
  fail "the dialog must carry a cancel button"
fi
if ! grep -Fq "disabled={Boolean(phrase)}" "$DIALOG"; then
  fail "the confirm button must start disabled when a phrase is required"
fi
if ! grep -Fq 'confirm-dialog' "$DIALOG"; then
  fail "the dialog must hand its confirmation back through an event"
fi
if ! grep -Fq 'atoms/Button' "$DIALOG" || ! grep -Fq 'atoms/TextField' "$DIALOG"; then
  fail "the dialog must compose the design system's Button and TextField atoms"
fi
if ! grep -Fq "export { default as ConfirmDialog }" "$DIALOG_INDEX"; then
  fail "the dialog molecule must have its barrel"
fi
if ! grep -Fq 'danger:' "$BUTTON"; then
  fail "the design system's button must offer a danger variant"
fi

echo "      - checking the portal records a 24-hour deletion request"
if ! grep -Fq "const DELETION_PHRASE = 'delete my account'" "$DELETION"; then
  fail "the confirmation phrase must live in one place"
fi
if ! grep -Fq 'const DELETION_DELAY_SECONDS = 24 * 60 * 60' "$DELETION"; then
  fail "the delay must be 24 hours"
fi
if ! grep -Fq "fs.openSync(temp, 'wx', 0o600)" "$DELETION"; then
  fail "the temporary request must be created exclusively and privately"
fi
if ! grep -Fq 'fs.linkSync(temp, file)' "$DELETION"; then
  fail "the request must be published atomically with an exclusive link"
fi
if ! grep -Fq 'deletionKey' "$DELETION" || ! grep -Fq 'slugHash' "$DELETION"; then
  fail "deletion requests must be keyed by the hashed slug"
fi
if ! grep -Fq 'pendingPath(dir, slugHash)' "$DELETION"; then
  fail "pending deletion records must use one hashed slot per slug"
fi
if ! grep -Fq "confirmationAccepted" "$DELETION"; then
  fail "the confirmation phrase must be checked by a named rule"
fi
if ! grep -Fq "requestDeletion" "$DELETION"; then
  fail "the deletion module must record the request"
fi
if ! grep -Fq "deletionStatus" "$DELETION"; then
  fail "the deletion module must report the pending request"
fi
if ! grep -Fq "url.pathname === '/account/deletion'" "$SERVER"; then
  fail "the portal must serve the deletion resource"
fi
if ! grep -Fq "confirmationAccepted(" "$SERVER"; then
  fail "the portal must refuse a confirmation it was not given exactly"
fi
if ! grep -Fq "requestDeletion(DELETION_DIR" "$SERVER"; then
  fail "the portal must write the request onto the shared volume"
fi
if ! grep -Fq 'sub: session.sub' "$SERVER"; then
  fail "the removal request must carry the Keycloak subject for erasure"
fi
if ! grep -Fq "trustedWriteOrigin(req, host)" "$SERVER"; then
  fail "the write must come from the platform's own page"
fi
if ! grep -Fq 'DELETION_DIR' "$SITES"; then
  fail "the sites deployment must mount the deletion request directory"
fi
if ! grep -Fq 'value: /data/deletions' "$SITES"; then
  fail "the portal's deletion directory must be the shared volume path"
fi
if ! grep -Fq 'PLATFORM_ADMIN_LOGIN' "$SITES"; then
  fail "the sites deployment must name the platform administrator login"
fi
if ! grep -Fq 'function deletionPolicy' "$SERVER"; then
  fail "the deletion policy must refuse previews and the platform administrator"
fi
if ! grep -Fq 'preview' "$SERVER" || ! grep -Fq 'platform-admin' "$SERVER" ||
  ! grep -Fq 'token-owner' "$SERVER"; then
  fail "the deletion policy must carry preview, platform-admin and token-owner reasons"
fi
if ! grep -Fq 'deletionTokenOwners' "$SERVER" || ! grep -Fq '.token-owner' "$DELETION"; then
  fail "the portal must refuse the seeder's actual token owners"
fi
if ! grep -Fq 'deletionDeclaredAccounts' "$SERVER" || ! grep -Fq '.declared' "$DELETION"; then
  fail "the portal must refuse the seeder's declared accounts"
fi
if ! grep -Fq "reason: 'declared'" "$SERVER"; then
  fail "the deletion policy must carry the declared refusal reason"
fi
grep -Fq "reason: 'policy-unavailable'" "$SERVER" &&
  grep -Fq 'the declared account list could not be read' "$SERVER" &&
  grep -Fq "'policy-unavailable':" "$PAGE" ||
  fail "an unreadable declared list must fail closed and be explained"
grep -Fq 'could not publish the declared account list' "$SEED" ||
  fail "a failed declared-list publication must fail the seed pass"
if ! grep -Fq 'forgejo_token_owner' "$SEED"; then
  fail "the seeder must resolve the cached token owner from Forgejo"
fi
if ! grep -Fq 'could not resolve the owner of a cached Forgejo token' "$SEED"; then
  fail "the seeder must fail closed when a token owner lookup fails"
fi
if ! grep -Fq 'created: result.created' "$SERVER"; then
  fail "the portal must say whether the request is fresh or keeps an earlier due time"
fi
if ! grep -Fq 'body.failed' "$PAGE"; then
  fail "the page must surface a refused removal request"
fi
if ! grep -Fq "declared:" "$PAGE"; then
  fail "the page must explain the declared-account refusal"
fi
if ! grep -Fq 'slugHash' tests/e2e/helpers/keycloak-admin.js ||
  ! grep -Fq '${slugHash}.${requestId}.json' tests/e2e/helpers/keycloak-admin.js; then
  fail "the e2e removal helper must write a hashed immutable request record"
fi
if ! grep -Fq 'scheduled for removal' "$SERVER"; then
  fail "the portal must block storage writes while removal is pending"
fi
if ! grep -Fq 'storageWrites' "$SERVER"; then
  fail "the portal must refuse scheduling while a storage write is in flight"
fi
if ! grep -Fq 'keycloak_disable_user' "$SEED" || ! grep -Fq 'nextcloud_verify_absent' "$SEED"; then
  fail "removal must disable sign-in before Nextcloud and verify it stays gone"
fi
if ! grep -Fq "'deletions'" src/apps/sites/signup.js ||
  ! grep -Fq "CONTROL_DIRS" "$DELETION"; then
  fail "sign-up and deletion must reserve the control-directory names"
fi

echo "      - checking the seeder carries out a due removal everywhere"
if ! grep -Fq 'DELETION_DIR' "$CRONJOB"; then
  fail "the seeder CronJob must receive the deletion directory"
fi
if ! grep -A1 'name: DELETION_DIR' "$CRONJOB" | grep -Fq 'value: /data/deletions'; then
  fail "the seeder must read the same deletion directory as the portal"
fi
if ! grep -Fq 'Account removal requests' "$SEED"; then
  fail "the seeder must process pending account removals"
fi
if ! grep -Fq 'deletion_due' "$SEED"; then
  fail "a request must be acted on only once it is due"
fi
if ! grep -Fq 'user:delete' "$SEED"; then
  fail "removal must delete the Nextcloud account and its files"
fi
if ! grep -Fq 'files_external:delete' "$SEED"; then
  fail "removal must delete the member's drive mount configuration"
fi
if ! grep -Fq 'files_external:applicable --remove-user' "$SEED"; then
  fail "removal must detach only the user from a shared mount"
fi
if ! grep -Fq '[ "${users}" = "1" ] && [ "${groups}" = "0" ]' "$SEED"; then
  fail "a mount restricted to one user must be deleted, not made global"
fi
if ! grep -Fq "cannot verify \${uid}'s data is gone" "$SEED"; then
  fail "a missing Nextcloud deployment must keep the removal pending"
fi
if ! grep -Fq 'refusing to delete control directory' "$SEED"; then
  fail "site data cleanup must never delete the control directories"
fi
if ! grep -Fq 'still holds namespace buckets' "$SEED"; then
  fail "Garage purge must revalidate before reporting the account gone"
fi
if ! grep -Fq 'sites_pause_sync' "$SEED" || ! grep -Fq 'sites_drain_owner' "$SEED"; then
  fail "site data removal must pause sync and drain owner build jobs"
fi
if ! grep -Fq 'could not read the sites-sync deployment' "$SEED" ||
  ! grep -Fq 'to resume' "$SEED"; then
  fail "sync pause/resume must only skip an explicit NotFound deployment"
fi
if ! grep -Fq 'still exists after removal' "$SEED"; then
  fail "site data removal must verify the directories stay absent"
fi
if ! grep -Fq 'resources: ["jobs"]' "$RBAC"; then
  fail "the seeder needs batch jobs to drain site builds for a removed account"
fi
if ! grep -Fq 'forgejo admin user delete' "$SEED" || ! grep -Fq -- '--purge' "$SEED"; then
  fail "removal must purge the Forgejo account, repositories and organisations"
fi
if ! grep -Fq 'aws-cli' "$DOCKERFILE"; then
  fail "the seeder image needs an S3 client to empty Garage buckets before deletion"
fi
if ! grep -Fq 's3 rm' "$SEED"; then
  fail "removal must empty each Garage bucket before deleting it"
fi
if ! grep -Fq 'DeleteBucket' "$SEED"; then
  fail "removal must delete every Garage bucket in the account namespace"
fi
if ! grep -Fq 's3-member-${slug}' "$SEED"; then
  fail "removal must delete the account's S3 key Secret"
fi
if ! grep -Fq '.scm/${owner}' "$SEED"; then
  fail "removal must delete the member's site repository cache"
fi
if ! grep -Fq 'sites_delete_data "${deletion_owner}"' "$SEED"; then
  fail "site data is named after the forge owner, not the bucket slug"
fi
if ! grep -Fq 'SEED_DELETION_BLOCKED' "$SEED"; then
  fail "an incomplete declared-user removal must not be recreated mid-pass"
fi
if ! grep -Fq '.declared' "$SEED" || ! grep -Fq 'refusing to remove the realm-declared account' "$SEED"; then
  fail "the seeder must publish and refuse realm-declared accounts"
fi
grep -Fq 'publish_shared_file "${deletion_dir}/.declared"' "$SEED" &&
  grep -Fq 'mv -f "${tmp}" "${target}"' "$SEED" ||
  fail "the seeder must publish the declared list atomically"
grep -Fq 'could not publish the declared account list' "$SEED" ||
  fail "failed declared-list publication must be visible"
if ! grep -Fq 'cleanup_signup_request' "$SEED"; then
  fail "removal must release the signup request that reserved the address"
fi
if ! grep -Fq 'feedback_delete_account "${deletion_login}"' "$SEED"; then
  fail "removal must purge the member's feedback rows and screenshots"
fi
if ! grep -Fq 'feedback_delete_account() {' "$SEED" ||
  ! grep -Fq 'DELETE FROM feedback WHERE author_sub' "$SEED" ||
  ! grep -Fq 'DELETE FROM feedback_comments WHERE author_sub' "$SEED"; then
  fail "feedback removal must delete the member's reports and comments by subject"
fi
if ! grep -Fq 's3://feedback-attachments/${key}' "$SEED" ||
  ! grep -Fq 'sites-feedback' "$SEED"; then
  fail "feedback removal must delete the member's screenshots from the platform bucket"
fi
if ! grep -Fq 'gateway_list_keys 2>/dev/null | jq' "$SEED"; then
  fail "feedback removal must page the key list, not read one page"
fi
if grep -Fq 'keycloak_user_id' "$SEED"; then
  fail "removal must not resolve a missing subject by the login"
fi
if ! grep -Fq 'ignoring removal request without a subject' "$SEED"; then
  fail "a removal request without a subject must be ignored, not guessed at"
fi
if ! grep -Fq "tr '[:upper:]' '[:lower:]'" "$SEED"; then
  fail "the removal subject must be normalized to the lowercase bucket namespace"
fi
if ! grep -Fq 'SUB.test(sub)' "$DELETION" || ! grep -Fq "typeof sub !== 'string'" "$DELETION"; then
  fail "the portal must refuse a removal request without a Keycloak subject"
fi
fb_block="$(awk '/^feedback_delete_account\(\)/{flag=1} flag{print} flag && /^}$/{exit}' "$SEED")"
[ -n "$fb_block" ] || fail "could not extract the feedback removal helper"
if grep -Fq 'author_login' <<<"$fb_block"; then
  fail "feedback removal must match only the Keycloak subject, never the login"
fi
if ! grep -Fq "author_sub = :'sub'::uuid" <<<"$fb_block"; then
  fail "feedback rows must be matched by the Keycloak subject"
fi
# psql -c does not substitute :'sub', so a subject query with -c is a syntax
# error at run time; both of them travel on stdin with -f - instead.
if grep -E -- '-c' <<<"$fb_block" | grep -Fq ":'sub'"; then
  fail "a :'sub' query must not use psql -c; it does not substitute"
fi
fb_stdin="$(grep -Fc -- '-f -' <<<"$fb_block" || true)"
[ "${fb_stdin}" -ge 2 ] ||
  fail "both subject queries must travel on stdin with psql -f -"
if ! grep -Fq 'refusing to guess at feedback rows' <<<"$fb_block"; then
  fail "feedback removal without a subject must fail rather than guess"
fi
if ! grep -Fq 'INSERT INTO feedback_erasures' <<<"$fb_block" ||
  ! grep -Fq 'CREATE TABLE IF NOT EXISTS feedback_erasures' <<<"$fb_block"; then
  fail "feedback removal must mark the erasure before deleting so no write lands after"
fi
marker_line="$(grep -n 'INSERT INTO feedback_erasures' "$SEED" | sed -n '1p' | cut -d: -f1 || true)"
present_line="$(grep -n "to_regclass('public.feedback')" "$SEED" | sed -n '1p' | cut -d: -f1 || true)"
[ -n "$marker_line" ] && [ -n "$present_line" ] && [ "$marker_line" -lt "$present_line" ] ||
  fail "the erasure marker must be written even when the feedback table is absent"
if ! grep -Fq 'for pass in 1 2 3' <<<"$fb_block" ||
  ! grep -Fq 'remain after removal' <<<"$fb_block"; then
  fail "feedback removal must converge on late writes before calling the removal done"
fi
if ! grep -Fq "jq -r '.sub // empty'" "$SEED"; then
  fail "the seeder must read the subject the portal recorded on the request"
fi
s3_line="$(grep -n 's3 rm "s3://feedback-attachments' "$SEED" | sed -n '1p' | cut -d: -f1 || true)"
fb_delete_line="$(grep -n 'DELETE FROM feedback WHERE' "$SEED" | sed -n '1p' | cut -d: -f1 || true)"
[ -n "$s3_line" ] && [ -n "$fb_delete_line" ] && [ "$s3_line" -lt "$fb_delete_line" ] ||
  fail "feedback screenshots must be removed before their rows, so a retry can find them"
# Every destructive step waits for the previous one, and the realm user is
# deleted last: a failure stops the pass and is retried idempotently.
gates="$(grep -c 'if \[ "${deletion_ok}" = yes \]; then' "$SEED" || true)"
[ "$gates" -ge 5 ] || fail "each destructive step must wait for the previous one"
kc_line="$(grep -n 'keycloak_delete_user "\${deletion_login}"' "$SEED" | sed -n '1p' | cut -d: -f1 || true)"
garage_line="$(grep -n 'storage_delete_account "\${deletion_slug}" "\${deletion_namespace}"' "$SEED" | sed -n '1p' | cut -d: -f1 || true)"
[ -n "$kc_line" ] || fail "removal must delete the Keycloak account"
[ -n "$garage_line" ] || fail "removal must delete the account's storage"
[ "$kc_line" -gt "$garage_line" ] ||
  fail "the Keycloak account must be deleted after its storage, so a retry stays possible"
feedback_line="$(grep -n 'feedback_delete_account "${deletion_login}"' "$SEED" | sed -n '1p' | cut -d: -f1 || true)"
[ -n "$feedback_line" ] || fail "removal must delete the member's feedback"
[ "$kc_line" -gt "$feedback_line" ] ||
  fail "the Keycloak account must be deleted after its feedback, so a retry can find its subject"
if ! grep -Fq 'user:list --output=json --limit=0' "$SEED" || ! grep -Fq 'nextcloud_purge_comments' "$SEED"; then
  fail "Nextcloud removal must verify the user exists and purge its comments first"
fi
if ! grep -Fq 'gateway_list_buckets' "$SEED" || ! grep -Fq 'gateway_list_keys' "$SEED"; then
  fail "storage cleanup must list buckets and keys through the gateway"
fi
if ! grep -Fq 'storage_key_owned' "$SEED" || ! grep -Fq 'ListKeysInfo' "$SEED"; then
  fail "storage cleanup must prove each key is owned before deleting it"
fi
if ! grep -Fq 'storage_state_save' "$SEED" || ! grep -Fq '.storage-' "$SEED"; then
  fail "storage cleanup must persist verified key ids across retries"
fi
if grep -Fq 'leftover_temps' "$SEED" || grep -Fq 'orphan_creds' "$SEED"; then
  fail "Garage cleanup must not delete keys identified only by name"
fi
if ! grep -Fq 'no seeded key grant proves ownership' "$SEED"; then
  fail "Garage cleanup must refuse a bucket whose ownership is not proven"
fi
if ! grep -Fq 'unproven namespace buckets remain' "$SEED"; then
  fail "an unproven namespace bucket must leave the removal incomplete"
fi
if ! grep -Fq 'credential key ${kid}' "$SEED"; then
  fail "Garage cleanup must remove discovered credentials before their bucket"
fi
if ! grep -Fq '.token-owner' "$SEED"; then
  fail "the seeder must publish its token owner for the portal policy"
fi
if ! grep -Fq 'refusing to remove the platform administrator' "$SEED"; then
  fail "the seeder must refuse to remove the cached token owner"
fi
if ! grep -Fq 'signup_cleanup_dir' "$SEED"; then
  fail "host deletion must still clean the sign-up reservation next to the volume"
fi
if ! grep -Fq 'verbs: ["get", "list", "create", "update", "patch", "delete"]' "$RBAC"; then
  fail "the seeder needs delete on Secrets to remove the account's S3 key Secret"
fi

echo "      - checking Nextcloud's drop_account app is considered, not installed"
if ! grep -Fq 'drop_account' "$NEXTCLOUD_README"; then
  fail "the Nextcloud README must record what drop_account does and why it is not installed"
fi
if grep -Fq 'drop_account' src/apps/nextcloud/scripts/seed.sh; then
  fail "drop_account must not be enabled: removal is orchestrated centrally"
fi

echo "    - account removal contract is valid"
