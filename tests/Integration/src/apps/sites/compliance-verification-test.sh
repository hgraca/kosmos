#!/usr/bin/env bash
# Compliance verification: cross-cutting checks over the registers, pages,
# consent records, erasure/export, external origins, retention and doc parity.

set -euo pipefail

fail() {
  echo "COMPLIANCE VERIFICATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the GDPR compliance invariants"

LEGAL="docs/legal"
for doc in README.md controller.md ropa.md lawful-bases.md dpia-screening.md \
  retention-schedule.md breach-response.md breach-register.md dsar-procedure.md \
  dsar-register.md processors-and-transfers.md security.md; do
  [ -f "$LEGAL/$doc" ] || fail "missing legal document: $LEGAL/$doc"
done

echo "      - checking the legal pages exist and are linked"
PAGES="src/apps/sites/platform/src/pages"
for page in privacy terms cookies imprint; do
  [ -f "$PAGES/${page}.astro" ] || fail "missing page /$page"
  [ -f "src/apps/sites/platform/src/legal/${page}.mjs" ] ||
    fail "missing shared legal module for /$page"
done
grep -Fq '<SiteFooter />' src/design-system/components/templates/BaseLayoutWithHeader/BaseLayoutWithHeader.astro ||
  fail "portal pages must render the legal footer"
grep -Fq 'https://kosmos.local/privacy' src/apps/sites/template/src/pages/index.astro ||
  fail "tenant footer must link the absolute legal pages"

echo "      - checking the privacy notice Art. 13 elements and terms single source"
for marker in 'Who we are' 'Lawful bases' 'Art. 13(2)(e)' 'Your rights' \
  'Art. 13(2)(d)' 'Autoriteit Persoonsgegevens'; do
  grep -Fq "$marker" src/apps/sites/platform/src/legal/privacy.mjs ||
    fail "privacy notice is missing: $marker"
done
grep -Fq 'TERMS_SECTIONS.map' "$PAGES/signup.astro" ||
  fail "sign-up must render the shared terms sections"
grep -Fq 'TERMS_VERSION' src/apps/sites/platform/src/legal/terms.mjs ||
  fail "terms module must export the version"

echo "      - checking consent, erasure and export invariants"
grep -Fq "validateTesterConsent(fields && fields.consent)" src/apps/sites/server.js ||
  fail "tester sign-up must require consent"
grep -Fq 'consent_at timestamptz' src/apps/sites/tester.js ||
  fail "tester_signups must store consent proof"
grep -Fq 'tester_delete_signups' src/scripts/seed-platform.sh ||
  fail "deletion executor must purge tester rows"
grep -Fq 'termsAcceptedAt: $termsAcceptedAt' src/scripts/export-accounts.sh ||
  fail "account export must include terms acceptance"
grep -Fq 'testerSignups: $testerSignups' src/scripts/export-accounts.sh ||
  fail "account export must include tester records"
grep -Fq 'termsVersion' src/apps/sites/signup.js ||
  fail "sign-up validation must carry the terms version"

echo "      - checking no page loads an external origin"
if grep -rnE '(src|href)="https?://' src/design-system/components src/apps/sites/platform/src src/apps/sites/template/src |
  grep -vE 'kosmos\.local' >/dev/null; then
  fail "a page still references an external origin"
fi
if grep -Fq 'unpkg.com' src/design-system/components/templates/CmsAdmin/CmsAdmin.astro; then
  fail "the CMS must not load Decap from unpkg.com"
fi

echo "      - checking retention, secret protection and audit config"
grep -Fq 'BACKUP_RETENTION_DAYS' src/scripts/backup.sh ||
  fail "backup retention must be enforced"
grep -Fq 'umask 077' src/scripts/backup.sh || fail "backup must run under umask 077"
grep -Fq '"eventsEnabled": true' src/apps/keycloak/config/kosmos-realm.json ||
  fail "Keycloak events must be enabled"
grep -Fq '"eventsExpiration": 7776000' src/apps/keycloak/config/kosmos-realm.json ||
  fail "Keycloak events must expire after 90 days"
grep -Fq "action: 'deletion.request'" src/apps/sites/server.js ||
  fail "portal actions must be audited"

echo "      - checking retention schedule parity with the code constraints"
grep -Fq '24 h' "$LEGAL/retention-schedule.md" ||
  fail "retention schedule must record the 24-hour export/deletion windows"
grep -Fq '30 days' "$LEGAL/retention-schedule.md" ||
  fail "retention schedule must record the 30-day windows"
grep -Fq '12 months' "$LEGAL/retention-schedule.md" ||
  fail "retention schedule must record the 12-month tester/audit windows"
grep -Fq '90 days' "$LEGAL/retention-schedule.md" ||
  fail "retention schedule must record the 90-day events window"
grep -Fq 'deletion.request' src/apps/sites/audit.js ||
  if grep -Fq "ACTIONS" src/apps/sites/audit.js; then :; else fail "audit module must whitelist actions"; fi

echo "      - checking documentation parity"
grep -Fq 'security.md' "$LEGAL/README.md" || fail "README must index security.md"
grep -Fq 'Removed' "$LEGAL/processors-and-transfers.md" ||
  fail "the processor register must record the unpkg removal"
for cookie in kosmos_cms 'kosmos_cms_<ref>' kosmos_login_state kosmos-theme _oauth2_proxy; do
  grep -Fq "$cookie" src/apps/sites/platform/src/legal/cookies.mjs ||
    fail "cookie policy is missing: $cookie"
done

echo "    compliance verification contract is valid"
