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
grep -Fq 'kosmos-core' "$EXPORT" || fail "the export must read tester_signups from kosmos-core"
grep -Fq 'tester_signups' "$EXPORT" || fail "the export must query tester_signups"

echo "      - checking name rectification through the session service"
grep -Fq 'accountName' "$SESSIONS" ||
  fail "sessions must route the name update"
grep -Fq '/name$' "$SESSIONS" ||
  fail "sessions must match the name endpoint"
grep -Fq 'firstName, lastName' "$SESSIONS" || fail "sessions must send the new name"
grep -Fq "url.pathname === '/account/name'" "$SERVER" ||
  fail "the portal must serve the name update route"
grep -Fq 'trustedWriteOrigin(req, host)' "$SERVER" ||
  fail "the name update must check the origin"
grep -Fq "action: 'rectification.name'" "$SERVER" ||
  fail "the name change must be audited"
grep -Fq "rectification.name" "$AUDIT" ||
  fail "the audit module must allow the name action"
grep -Fq 'action="/account/name"' "$ACCOUNT" ||
  fail "the account page must offer the name form"

echo "    access and portability contract is valid"
