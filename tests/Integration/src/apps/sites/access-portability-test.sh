#!/usr/bin/env bash
# Access and portability: export carries terms acceptance and tester records,
# and the member can rectify their first and last name.

set -euo pipefail

fail() {
  echo "ACCESS PORTABILITY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating export completeness and name rectification"

EXPORT="src/scripts/export-accounts.sh"
SERVER="src/apps/sites/server.js"
SESSIONS="src/apps/sites/sessions.js"
AUDIT="src/apps/sites/audit.js"
ACCOUNT="src/apps/sites/platform/src/pages/account.astro"

for f in "$EXPORT" "$SERVER" "$SESSIONS" "$AUDIT" "$ACCOUNT"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the export carries terms acceptance and tester records"
grep -Fq 'termsVersion: $termsVersion' "$EXPORT" ||
  fail "account.json must carry termsVersion"
grep -Fq 'termsAcceptedAt: $termsAcceptedAt' "$EXPORT" ||
  fail "account.json must carry termsAcceptedAt"
grep -Fq 'testerSignups: $testerSignups' "$EXPORT" ||
  fail "account.json must carry the tester sign-up records"
grep -Fq 'ACCEPTANCE_DIR' "$EXPORT" || fail "the export must read the acceptance record"
grep -Fq 'TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core' "$EXPORT" ||
  fail "the export must use the configured Talos Cloud Core database name"
grep -Fq 'TALOS_CLOUD_CORE_POSTGRESQL_DATABASE' src/apps/seeder/scripts/set-secrets.sh ||
  fail "the seeder environment must carry the configured database name"
grep -Fq 'tester_signups' "$EXPORT" || fail "the export must query tester_signups"
grep -Fq "to_regclass('public.tester_signups') IS NOT NULL" "$EXPORT" ||
  fail "the export must tolerate a not-yet-created tester_signups table"
grep -Fq 'f) tester_json="[]" ;;' "$EXPORT" ||
  fail "a missing tester_signups table must export an empty list"
grep -Fq 'the acceptance record for ${login} is malformed or unreadable' "$EXPORT" ||
  fail "a malformed acceptance record must fail the export"
grep -Fq '(.acceptedAt | type == "string" and length > 0)' "$EXPORT" ||
  fail "an acceptance record without a valid acceptedAt must fail the export"

echo "      - checking name rectification through the session service"
grep -Fq 'accountName' "$SESSIONS" ||
  fail "sessions must route the name update"
grep -Fq '/name$' "$SESSIONS" ||
  fail "sessions must match the name endpoint"
grep -Fq 'JSON.stringify({ firstName, lastName })' "$SESSIONS" ||
  fail "sessions must send the new name payload"
grep -Fq 'body.firstName' "$SESSIONS" && grep -Fq 'body.lastName' "$SESSIONS" ||
  fail "sessions must read both name fields from the request"
grep -Fq "url.pathname === '/account/name'" "$SERVER" ||
  fail "the portal must serve the name update route"
grep -Fq 'trustedWriteOrigin(req, host)' "$SERVER" ||
  fail "the name update must check the origin"
grep -Fq "action: 'rectification.name'" "$SERVER" ||
  fail "the name change must be audited"
name_audit=$(grep -n "action: 'rectification.name'" "$SERVER" | head -1 | cut -d: -f1)
name_fetch=$(grep -n 'encodeURIComponent(session.sub)}/name' "$SERVER" | head -1 | cut -d: -f1)
[ "$name_audit" -lt "$name_fetch" ] ||
  fail "the name change must be recorded before the provider call"
if awk '/^[[:space:]]+const answer = await fetch.*\/name`/{f=1} f{print} f && /^    }\);$/{exit}' "$SERVER" | grep -Fq auditRecord; then
  fail "the name change must use the fail-closed audited helper, not a post-mutation record"
fi
grep -Fq "rectification.name" "$AUDIT" ||
  fail "the audit module must allow the name action"
grep -Fq 'action="/account/name"' "$ACCOUNT" ||
  fail "the account page must offer the name form"
# The form belongs to the signed-in panel, never visible to anonymous visitors.
panel="$(awk '/<Card as="dl" data-account-panel/{f=1} f{print} f && /<\/Card>/{exit}' "$ACCOUNT")"
grep -Fq 'action="/account/name"' <<<"$panel" ||
  fail "the name form must sit inside the signed-in account panel"
[ "$(grep -c 'action="/account/name"' "$ACCOUNT")" -eq 1 ] ||
  fail "the name form must appear once"

echo "    access and portability contract is valid"
