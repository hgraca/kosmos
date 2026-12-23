#!/usr/bin/env bash
# Terms-acceptance and tester-consent records: persisted proof, fail-closed
# writes, resumable seeding, erasure with the account, and a confirm-then-POST
# unsubscribe link that requires an unpredictable signing secret.

set -euo pipefail

fail() {
  echo "CONSENT RECORDS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating consent records and unsubscribe security"

SERVER="src/apps/sites/server.js"
TESTER="src/apps/sites/tester.js"
ACCEPTANCE="src/apps/sites/acceptance.js"
ACCOUNT="src/apps/sites/platform/src/pages/account.astro"
SEED="src/scripts/seed-platform.sh"
DOCKERFILE="src/apps/sites/Dockerfile"

for f in "$SERVER" "$TESTER" "$ACCEPTANCE" "$ACCOUNT" "$SEED" "$DOCKERFILE"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking acceptance records are persisted and reported honestly"
grep -Fq 'acceptance.js' "$DOCKERFILE" ||
  fail "the sites image must copy acceptance.js"
grep -Fq 'const { record: recordAcceptance, read: readAcceptance }' "$SERVER" ||
  fail "the server must load the acceptance store"
grep -Fq 'if (!recordAcceptance(ACCEPTANCE_DIR, session.login, TERMS_VERSION, acceptedAt))' "$SERVER" ||
  fail "/account/terms must fail when the acceptance cannot be recorded"
grep -Fq "the acceptance could not be recorded" "$SERVER" ||
  fail "/account/terms must answer an error on a failed write"
grep -Fq 'acceptance.termsVersion === TERMS_VERSION' "$SERVER" ||
  fail "/login/session must report whether the current terms are accepted"
grep -Fq 'mode: 0o700' "$ACCEPTANCE" || fail "the acceptance directory must be 0700"
grep -Fq 'mode: 0o600' "$ACCEPTANCE" || fail "the acceptance record must be 0600"
grep -Fq 'crypto.randomBytes(8).toString('"'"'hex'"'"')' "$ACCEPTANCE" ||
  fail "the portal acceptance writer must use unique temporary files"
if grep -Fq 'process.pid' "$ACCEPTANCE"; then
  fail "a PID-based temporary name collides across containers"
fi

echo "      - checking the account page prompts for updated terms"
grep -Fq "action=\"/account/terms\"" "$ACCOUNT" ||
  fail "the account page must post to /account/terms"
grep -Fq 'data-terms-form' "$ACCOUNT" || fail "the account page needs the terms form hook"
grep -Fq 'data-terms-card' "$ACCOUNT" || fail "the account page needs the terms card"
grep -Fq 'terms.accepted === false' "$ACCOUNT" ||
  fail "the account page must show the terms card only when unaccepted"
grep -Fq "fetch('/account/terms'" "$ACCOUNT" ||
  fail "the account page must submit the acceptance"
grep -Fq "import { Checkbox } from '@design-system/components/atoms/Checkbox'" "$ACCOUNT" ||
  fail "the terms form must use the design-system Checkbox"

echo "      - checking consent links sit outside the checkbox labels"
INDEX_PAGE="src/apps/sites/platform/src/pages/index.astro"
for page in "$INDEX_PAGE" "$ACCOUNT"; do
  if awk '/<Checkbox/{f=1} f{print} f && /<\/Checkbox>/{f=0}' "$page" | grep -Fq '<Link'; then
    fail "$page must not nest a link inside a checkbox label"
  fi
done

echo "      - checking the tester unsubscribe needs a secret and an explicit POST"
grep -Fq 'const TESTER_LIST_ON = CORE_DB_ON && SIGNUP_KEY.length >= 32;' "$SERVER" ||
  fail "tester list operations must require an unpredictable signing secret"
grep -Fq 'const TESTER_ON = TESTER_LIST_ON && Boolean(MAIL_HOST);' "$SERVER" ||
  fail "new tester sign-ups must also require a mail host"
for method in GET POST; do
  unsub_region="$(awk -v method="req.method === '$method'" '/url.pathname === .\/tester-signups\/unsubscribe./ && index($0, method) {f=1} f{print} f && /^  }/{exit}' "$SERVER")"
  grep -Fq 'TESTER_LIST_ON' <<<"$unsub_region" ||
    fail "unsubscribe $method must work without SMTP when the database and key are available"
done
if grep -Fq "'talos-cloud-tester'" "$SERVER"; then
  fail "the unsubscribe HMAC must not fall back to a constant secret"
fi
grep -Fq 'unsubscribeConfirm(res, email, token)' "$SERVER" ||
  fail "a GET must show the unsubscribe confirmation"
tester_post_region="$(awk '/url.pathname === .\/tester-signups. && req.method === .POST./{f=1} f{print} f && /readForm\(req\)/{exit}' "$SERVER")"
grep -Fq 'trustedWriteOrigin(req, host)' <<<"$tester_post_region" ||
  fail "the tester sign-up must require a trusted origin"
grep -Fq 'this sign-up must come from the site' <<<"$tester_post_region" ||
  fail "a cross-origin tester sign-up must be refused"
get_region="$(awk '/url.pathname === .\/tester-signups\/unsubscribe. && req.method === .GET./{f=1} f{print} f && /^  }/{exit}' "$SERVER")"
if grep -Fq 'removeTesterSignup' <<<"$get_region"; then
  fail "a GET fetch must never remove the tester sign-up"
fi
post_region="$(awk '/url.pathname === .\/tester-signups\/unsubscribe. && req.method === .POST./{f=1} f{print} f && /^  }/{exit}' "$SERVER")"
grep -Fq 'removeTesterSignup(coreDatabase(), email)' <<<"$post_region" ||
  fail "a POST must perform the unsubscribe"
grep -Fq 'unsubscribeConfirm' "$SERVER" || fail "missing the confirm page"
INDEX="src/apps/sites/platform/src/pages/index.astro"
CONTENT="src/apps/sites/platform/src/content/site/index.md"
CONFIG="src/apps/sites/platform/public/admin/config.yml"
grep -Fq "outcome === 'unsubscribed'" "$INDEX" ||
  fail "the landing page must handle the unsubscribe outcome"
grep -Fq 'data-tester-unsubscribed' "$INDEX" ||
  fail "the landing page needs an unsubscribe confirmation notice"
grep -Fq 'sendJSON(res, 200, { available: TESTER_ON })' "$SERVER" ||
  fail "availability must answer when the tester list is enabled without mail"
grep -Fq "body.available === false" "$INDEX" ||
  fail "the landing page must hide only the form when sign-up is unavailable"
grep -Fq "testerOutcome !== 'unsubscribed'" "$INDEX" ||
  fail "the unsubscribe confirmation must stay visible when sign-up is unavailable"
[ "$(grep -c 'testerForm.hidden = true' "$INDEX")" -ge 2 ] ||
  fail "the form must be hidden when the availability check fails or reports unavailable"
grep -Fq 'unsubscribed:' "$CONTENT" ||
  fail "the tester copy must carry the unsubscribe confirmation"
grep -Fq 'name: unsubscribed' "$CONFIG" ||
  fail "the CMS must expose the unsubscribe confirmation copy"
grep -Fq "redirect(res, '/?tester=consent#tester', 303)" "$SERVER" ||
  fail "a missing consent must answer a consent-specific outcome"
grep -Fq "outcome === 'consent'" "$INDEX" ||
  fail "the landing page must handle the missing-consent outcome"
grep -Fq 'data-consent=' "$INDEX" ||
  fail "the landing page must carry the consent-required message"
grep -Fq 'consent:' "$CONTENT" ||
  fail "the tester copy must carry the consent-required message"
grep -Fq 'name: consent' "$CONFIG" ||
  fail "the CMS must expose the consent-required copy"

echo "      - checking legacy tester rows gain consent without losing state"
grep -Fq 'SET consent_at = coalesce(consent_at, $2)' "$TESTER" ||
  fail "a resubmission must record consent on a legacy row"
grep -Fq 'consent_version = coalesce(consent_version, $3)' "$TESTER" ||
  fail "a resubmission must record the consent version on a legacy row"

echo "      - checking seeding persists acceptance resumably and erases it"
grep -Fq 'persist_acceptance()' "$SEED" ||
  fail "the seeder needs a resumable acceptance writer"
grep -Fq 'if ! persist_acceptance "${request_file}" "${request_email}"' "$SEED" ||
  fail "a created or resumed request must retry the acceptance write"
grep -Fq 'the acceptance record could not be written' "$SEED" ||
  fail "the seeder must report a failed acceptance write as a retry"
grep -Fq 'request_proof=' "$SEED" ||
  fail "the seeder must derive a request-specific proof"
grep -Fq 'SEED_PROOF="${request_proof}"' "$SEED" ||
  fail "the provisioning script must receive the request proof"
grep -Fq 'attributes.talos-cloudSignup' "$SEED" ||
  fail "the seeder must store the proof on the realm user"
grep -Fq '${SEED_PROOF}:ready' "$SEED" ||
  fail "a ready attribute must let a retry skip provisioning"
grep -Fq 'mode=resumed' "$SEED" ||
  fail "the seeder must resume an owned half-provisioned user"
grep -Fq 'mark_request "${request_file}" failed taken' "$SEED" ||
  fail "an unrelated taken username must still fail visibly"
if grep -Fq 'keycloak_user_state' "$SEED" || grep -Fq 'createdTimestamp' "$SEED"; then
  fail "resumption must not rely on account creation time"
fi
if grep -Fq 'signup_marker_path' "$SEED" || grep -Fq 'acceptance_path' "$SEED"; then
  fail "no stale pre-create marker file may authorize a reset"
fi
if awk '/^[[:space:]]+taken\)$/{f=1} f{print} f && /;;/{exit}' "$SEED" | grep -Eq 'persist_acceptance|rm -f'; then
  fail "a taken request must never touch the existing account's acceptance record"
fi
grep -Fq 'if [ -f "${target}" ] && jq -e' "$SEED" ||
  fail "a provisioning retry must preserve a newer acceptance record"
grep -Fq 'ln "${tmp}" "${target}"' "$SEED" ||
  fail "the seeder must create the acceptance record atomically if absent"
grep -Fq 'mktemp "$(dirname "${target}")' "$SEED" ||
  fail "the seeder acceptance writer must use a unique temporary file"
grep -Fq 'DELETE FROM tester_signups WHERE consent_at IS NULL OR consent_version IS NULL' "$TESTER" ||
  fail "legacy tester rows without consent must be retired"
grep -Fq 'testerConsentEmail' "$TESTER" ||
  fail "an already-notified legacy subscriber needs a one-time unsubscribe notice"
grep -Fq 'UPDATE tester_signups SET consent_notice_claimed_at = now()' "$TESTER" ||
  fail "the unsubscribe notice must be claimed atomically before sending"
grep -Fq 'SET consent_notice_claimed_at = NULL' "$TESTER" ||
  fail "a failed notice must release its claim for retry"
grep -Fq 'could not send the consent notice' "$TESTER" ||
  fail "a failed unsubscribe notice must fail the request so it can be retried"
grep -Fq 'consent_notice_at' "$TESTER" ||
  fail "the tester table must record when the unsubscribe notice was sent"
grep -Fq 'update users/profile -r "$THEME" -s unmanagedAttributePolicy=ADMIN_EDIT' \
  src/apps/keycloak/scripts/bootstrap.sh ||
  fail "bootstrap must allow the admin-only signup attribute policy"
grep -Fq -- '-s enabled=false' "$SEED" ||
  fail "a partially provisioned account must stay disabled until ready"
grep -Fq 'keycloak_enable_user()' "$SEED" ||
  fail "enabling the account must be a separate step after acceptance"
persist_line="$(grep -n 'if ! persist_acceptance "${request_file}" "${request_email}"' "$SEED" | head -1 | cut -d: -f1)"
enable_call_line="$(grep -n 'if ! keycloak_enable_user "${request_email}"' "$SEED" | head -1 | cut -d: -f1)"
[ -n "$persist_line" ] && [ -n "$enable_call_line" ] && [ "$persist_line" -lt "$enable_call_line" ] ||
  fail "the account must be enabled only after acceptance is durable"
grep -Fq 'current_groups="$($K get "users/$uid/groups"' "$SEED" ||
  fail "the seeder must verify required groups before marking ready"
grep -Fq 'grep -qx "$g" || exit 1' "$SEED" ||
  fail "a missing required group must fail provisioning"
grep -Fq 'rm -f "$(acceptance_file_path "${deletion_login}")"' "$SEED" ||
  fail "account removal must delete the acceptance record"

echo "    consent records contract is valid"
