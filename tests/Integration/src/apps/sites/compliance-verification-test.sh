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
for page in privacy terms cookies imprint; do
  grep -Fq "{ label: '" src/design-system/components/molecules/SiteFooter/SiteFooter.astro ||
    fail "the portal footer must list its legal links"
  grep -Fq "href: '/${page}'" src/design-system/components/molecules/SiteFooter/SiteFooter.astro ||
    fail "the portal footer is missing the /${page} link"
  grep -Fq "https://\${PLATFORM_DOMAIN}/${page}" src/apps/sites/template/src/pages/index.astro ||
    fail "tenant footer must link the derived platform domain for /${page}"
done

echo "      - checking the privacy notice Art. 13 elements and terms single source"
for marker in 'Who we are' 'Lawful bases' 'Art. 13(2)(e)' 'Your rights' \
  'Art. 13(2)(d)' 'Autoriteit Persoonsgegevens'; do
  grep -Fq "$marker" src/apps/sites/platform/src/legal/privacy.mjs ||
    fail "privacy notice is missing: $marker"
done
grep -Fq 'TERMS_SECTIONS.map' "$PAGES/signup.astro" ||
  fail "sign-up must render the shared terms sections"
grep -Fq 'export const TERMS_VERSION' src/apps/sites/platform/src/legal/terms.mjs ||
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
# A URL is the platform's when its host ends in talos-cloud.local, or is built
# from the platform domain the build is configured with.
violations="$(grep -rhoiE "(src|href)[[:space:]]*[:=][[:space:]]*[\"\'\`]https?://[^\"\'\`]+" \
  src/design-system/components src/apps/sites/platform/src src/apps/sites/template/src |
  grep -viE "https?://(([a-z0-9-]+|\\$\\{[^}]+\\})\\.)?(talos-cloud\\.local|\\$\\{PLATFORM_DOMAIN\\})|https?://([a-z0-9-]+|\\$\\{[^}]+\\})\\.\\$\\{[A-Za-z]+\\}" || true)"
if [ -n "${violations}" ]; then
  fail "a page still references an external origin: ${violations}"
fi
if grep -Fq 'unpkg.com' src/design-system/components/templates/CmsAdmin/CmsAdmin.astro; then
  fail "the CMS must not load Decap from unpkg.com"
fi

echo "      - checking retention, secret protection and audit config"
grep -Fq 'BACKUP_RETENTION_DAYS' src/scripts/backup.sh ||
  fail "backup retention must be enforced"
grep -Fq 'umask 077' src/scripts/backup.sh || fail "backup must run under umask 077"
grep -Fq '"eventsEnabled": true' src/apps/keycloak/config/realm.json &&
  grep -Fq '"adminEventsEnabled": true' src/apps/keycloak/config/realm.json ||
  fail "Keycloak events and admin events must be enabled"
grep -Fq '"eventsExpiration": 7776000' src/apps/keycloak/config/realm.json ||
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
# The schedule's numbers must match what the code enforces.
grep -Fq 'BACKUP_RETENTION_DAYS:-30' src/scripts/backup.sh &&
  grep -Eq '^\| *Backups.*30 days' "$LEGAL/retention-schedule.md" ||
  fail "backup retention schedule row must match the 30-day prune in backup.sh"
grep -Fq '"eventsExpiration": 7776000' src/apps/keycloak/config/realm.json &&
  grep -Eq '^\| *Keycloak authentication / admin events.*90 days' "$LEGAL/retention-schedule.md" ||
  fail "Keycloak events expiry must match the 90-day schedule row"
grep -Fq "interval '12 months'" src/scripts/seed-platform.sh &&
  grep -Eq '^\| *`talos-cloud-core\.tester_signups`.*12 months' "$LEGAL/retention-schedule.md" ||
  fail "tester retention schedule row must match the 12-month sweep"
grep -Fq -- '-mmin +$((24 * 60))' src/scripts/seed-platform.sh &&
  grep -Eq '^\| *Sign-up request files.*24 h' "$LEGAL/retention-schedule.md" ||
  fail "sign-up request retention row must match the 24-hour sweep"
grep -Fq 'const TTL_MS = 24 * 60 * 60 * 1000;' src/apps/sites/export.js &&
  grep -Eq '^\| *Export request.*24 h' "$LEGAL/retention-schedule.md" ||
  fail "export retention row must match the 24-hour TTL"
grep -Eq '^\| *Mail .*Inbuxa.*mail\.<domain>:465' "$LEGAL/retention-schedule.md" &&
  grep -Eq '^\| *Mail .*app password' "$LEGAL/retention-schedule.md" &&
  grep -Eq '^\| *Mail .*Keycloak SSO' "$LEGAL/retention-schedule.md" ||
  fail "the Mail retention row must state the Inbuxa transport, app passwords and console SSO"
if grep -Eq '^\| *Mail .*pending' "$LEGAL/retention-schedule.md"; then
  fail "the Mail retention row must not say the production transport is pending"
fi
for register in "$LEGAL/retention-schedule.md" "$LEGAL/ropa.md" \
  "$LEGAL/processors-and-transfers.md"; do
  grep -Fq 'talos-cloud-<env>-inbuxa-blobs' "$register" ||
    fail "$(basename "$register") must place Inbuxa message blobs in their bucket"
done
grep -Eq '^\| *PostgreSQL \(shared\).*`inbuxa`' "$LEGAL/processors-and-transfers.md" ||
  fail "the shared PostgreSQL row must list the inbuxa database"
grep -Fq '`inbuxa` database' "$LEGAL/processors-and-transfers.md" ||
  fail "the Inbuxa row must name its inbuxa database"
grep -Fq 'const ACTIONS = new Set' src/apps/sites/audit.js ||
  fail "audit module must declare the action whitelist"
grep -Fq "'deletion.request'" src/apps/sites/audit.js ||
  fail "audit module must whitelist deletion.request"

echo "      - checking documentation parity"
grep -Fq 'security.md' "$LEGAL/README.md" || fail "README must index security.md"
grep -Fq '**Removed:** the `unpkg.com` Decap CMS bundle request is gone since S8' \
  "$LEGAL/processors-and-transfers.md" ||
  fail "the processor register must record the unpkg.com Decap CMS removal"
for cookie in talos_cloud_cms 'talos_cloud_cms_<ref>' talos_cloud_login_state talos-cloud-theme _oauth2_proxy; do
  grep -Fq "$cookie" src/apps/sites/platform/src/legal/cookies.mjs ||
    fail "cookie policy is missing: $cookie"
done

echo "    compliance verification contract is valid"
