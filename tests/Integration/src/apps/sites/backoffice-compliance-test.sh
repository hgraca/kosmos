#!/usr/bin/env bash
# The compliance profile backoffice: the operator's legal identity and
# data-protection decisions kept in talos-cloud-core and edited only by talos-cloud-admins.

set -euo pipefail

fail() {
  echo "BACKOFFICE COMPLIANCE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the compliance profile backoffice contract"

SERVER="src/apps/sites/server.js"
COMPLIANCE="src/apps/sites/compliance.js"
RATELIMIT="src/apps/sites/ratelimit.js"
DOCKER="src/apps/sites/Dockerfile"
UNIT="src/apps/sites/test/compliance.test.js"
PAGE="src/apps/sites/platform/src/pages/backoffice/compliance/index.astro"
VOUCHERS_PAGE="src/apps/sites/platform/src/pages/backoffice/index.astro"
INFO="src/design-system/components/molecules/InfoCallout/InfoCallout.astro"
INFO_BARREL="src/design-system/components/molecules/InfoCallout/index.ts"
ICON="src/design-system/components/atoms/Icon/Icon.astro"
ICON_TYPES="src/design-system/components/atoms/Icon/types.ts"
TEXTFIELD="src/design-system/components/atoms/TextField/TextField.astro"
README="src/apps/sites/README.md"

for f in "$SERVER" "$COMPLIANCE" "$RATELIMIT" "$DOCKER" "$UNIT" "$PAGE" \
  "$VOUCHERS_PAGE" "$INFO" "$INFO_BARREL" "$ICON" "$ICON_TYPES" "$TEXTFIELD" \
  "$README"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the profile table is a seeded singleton row"
grep -Fq 'CREATE TABLE IF NOT EXISTS compliance_profile' "$COMPLIANCE" ||
  fail "compliance_profile needs its table"
grep -Fq 'id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1)' "$COMPLIANCE" ||
  fail "the profile is one singleton row"
for field in controller_identity supervisory_authority eu_representative \
  jurisdiction_languages imprint_fields dpo_decision retention_periods \
  privacy_contact legal_reviewer lawful_basis_dpia_signoff hosting_launch_scope; do
  grep -Fq "${field} text NOT NULL DEFAULT ''" "$COMPLIANCE" ||
    fail "the schema must carry the ${field} column"
  grep -Fq "'${field}'" "$COMPLIANCE" ||
    fail "the field list must name ${field}"
done
grep -Fq 'updated_at timestamptz NOT NULL DEFAULT now()' "$COMPLIANCE" ||
  fail "the row must keep its update time"
grep -Fq 'updated_by text' "$COMPLIANCE" ||
  fail "the row must record who saved it"
grep -Fq 'ON CONFLICT (id) DO NOTHING' "$COMPLIANCE" ||
  fail "the example row must be seeded only when absent"
grep -Fq 'Talos Cloud B.V., Keizersgracht 123, 1015 CJ Amsterdam, Nederland, hallo@talos-cloud.eu' "$COMPLIANCE" ||
  fail "the Dutch controller example must be seeded"
grep -Fq 'Autoriteit Persoonsgegevens' "$COMPLIANCE" ||
  fail "the Dutch supervisory authority example must be seeded"
grep -Fq 'privacy@talos-cloud.eu' "$COMPLIANCE" ||
  fail "the privacy contact example must be seeded"
grep -Fq 'MAX_LENGTH = 2000' "$COMPLIANCE" ||
  fail "each field must be length-bounded"
grep -Fq 'FORM_BODY_LIMIT = FIELDS.length * MAX_LENGTH * 12' "$COMPLIANCE" ||
  fail "the form body cap must cover the validator worst case"
grep -Fq 'FORM_BODY_LIMIT,' "$COMPLIANCE" ||
  fail "the store must export the form body cap"
grep -Fq 'ON CONFLICT (id) DO UPDATE SET' "$COMPLIANCE" ||
  fail "saving must upsert the singleton row in place"

echo "      - checking the routes belong to the talos-cloud-admins group"
route_block="$(awk '/url\.pathname === .\/backoffice\/compliance\/profile./{flag=1} flag{print} flag && /^  }$/{exit}' "$SERVER")"
[ -n "$route_block" ] || fail "could not extract the compliance route block"
grep -Fq "url.pathname === '/backoffice/compliance/profile'" <<<"$route_block" ||
  fail "the portal must serve the compliance backoffice route"
! grep -Fq "url.pathname === '/account/second-factor/start'" <<<"$route_block" ||
  fail "the route extraction ran past the compliance block"
grep -Fq 'if (!isAdmin(session))' <<<"$route_block" ||
  fail "the route must refuse a member"
grep -Fq 'trustedWriteOrigin(req, host)' <<<"$route_block" ||
  fail "the write must check the origin"
grep -Fq 'PROFILE_LIMIT' <<<"$route_block" ||
  fail "saving must be rate-limited"
grep -Fq 'too many compliance profile requests from here' <<<"$route_block" ||
  fail "the route must carry its own throttle"
grep -Fq "require('./compliance')" "$SERVER" ||
  fail "the server must load the compliance store"
grep -Fq 'readComplianceProfile(pool)' <<<"$route_block" ||
  fail "the read route must go through the compliance store"
grep -Fq 'writeComplianceProfile(pool' <<<"$route_block" ||
  fail "the write route must go through the compliance store"
grep -Fq 'ensureComplianceSchemaReady()' <<<"$route_block" ||
  fail "the route must ensure the schema before reading or writing"
grep -Fq 'readForm(req, COMPLIANCE_FORM_BODY_LIMIT)' <<<"$route_block" ||
  fail "the profile form must accept the validator's worst-case body"
grep -Fq 'the request is too large' <<<"$route_block" ||
  fail "an over-cap body must answer 413"
grep -Fq 'field: checked.error' <<<"$route_block" ||
  fail "an invalid field must be named in the response"
grep -Fq 'the compliance store is not configured' <<<"$route_block" ||
  fail "the route must gate on the core database"
grep -Fq 'const PROFILE_LIMIT =' "$RATELIMIT" ||
  fail "ratelimit must export PROFILE_LIMIT"
grep -Fq 'PROFILE_LIMIT,' "$RATELIMIT" ||
  fail "ratelimit must export PROFILE_LIMIT"
grep -Fq 'compliance.js' "$DOCKER" ||
  fail "the image must copy compliance.js"

echo "      - checking the page renders the form, callouts and guard"
grep -Fq "from '@design-system/components/templates/BackofficeLayout'" "$PAGE" ||
  fail "the page must use the backoffice layout"
grep -Fq '<BackofficeLayout' "$PAGE" ||
  fail "the page must render the backoffice layout"
grep -Fq "from '@design-system/components/molecules/InfoCallout'" "$PAGE" ||
  fail "the page must use the InfoCallout molecule"
grep -Fq "from '@design-system/components/atoms/TextField'" "$PAGE" ||
  fail "the page must use the design-system TextField"
grep -Fq 'data-profile-form' "$PAGE" ||
  fail "the page must carry the profile form"
grep -Fq 'action="/backoffice/compliance/profile"' "$PAGE" ||
  fail "the form must target the compliance route"
grep -Fq 'Save profile' "$PAGE" ||
  fail "the form must offer a save button"
for field in controller_identity supervisory_authority eu_representative \
  jurisdiction_languages imprint_fields dpo_decision retention_periods \
  privacy_contact legal_reviewer lawful_basis_dpia_signoff hosting_launch_scope; do
  grep -Fq "name: '${field}'" "$PAGE" ||
    fail "the page must render the ${field} input"
done
grep -Fq '<InfoCallout slot="label-info"' "$PAGE" ||
  fail "each field label must carry the info callout"
grep -Fq 'watchSession' "$PAGE" ||
  fail "the page must follow the portal session"
grep -Fq 'session.admin' "$PAGE" ||
  fail "the page must refuse non-admins"
grep -Fq 'clearProfile()' "$PAGE" ||
  fail "the page must wipe the profile when the session changes or ends"
grep -Fq 'generation !== clearance' "$PAGE" ||
  fail "a save response must be discarded after the session changes"
grep -Fq "fetch('/backoffice/compliance/profile'," "$PAGE" ||
  fail "the page must read the profile route"
grep -Fq 'if (!at || !by)' "$PAGE" ||
  fail "the audit line must name its author"
grep -Fq 'label: '\''Compliance'\''' "$PAGE" ||
  fail "the compliance page must carry the Compliance rail item"
grep -Fq 'label: '\''Compliance'\''' "$VOUCHERS_PAGE" ||
  fail "the vouchers page must carry the Compliance rail item"
grep -Fq "href: '/backoffice/compliance'" "$PAGE" ||
  fail "the compliance rail item must link to the page"
grep -Fq "href: '/backoffice/compliance'" "$VOUCHERS_PAGE" ||
  fail "the vouchers rail must link to the compliance page"

echo "      - checking the info icon and callout are shared components"
grep -Fq "info" "$ICON_TYPES" || fail "the Icon types must name the info icon"
grep -Fq "document" "$ICON_TYPES" || fail "the Icon types must name the document icon"
grep -Fq '  info: [' "$ICON" || fail "the Icon must draw the info icon"
grep -Fq '  document: [' "$ICON" || fail "the Icon must draw the document icon"
grep -Fq '<slot name="label-info" />' "$TEXTFIELD" ||
  fail "TextField must offer a label-info slot beside the label"
grep -Fq 'data-info-toggle' "$INFO" || fail "the callout needs its toggle button"
grep -Fq 'data-info-panel' "$INFO" || fail "the callout needs its panel"
grep -Fq 'aria-expanded="false"' "$INFO" ||
  fail "the callout button must expose its expanded state"
grep -Fq 'aria-controls={panel}' "$INFO" ||
  fail "the callout button must point at its panel"
grep -Fq 'role="note"' "$INFO" ||
  fail "the callout panel must be a note"
grep -Fq 'More information about' "$INFO" ||
  fail "the callout button needs an accessible name"
grep -Fq 'getBoundingClientRect' "$INFO" ||
  fail "the callout must measure its position"
grep -Fq 'clientWidth' "$INFO" ||
  fail "the callout must clamp to the viewport"
grep -Fq 'panel.style.left' "$INFO" ||
  fail "the callout must place itself inside the viewport"
grep -Fq "export { default as InfoCallout } from './InfoCallout.astro';" "$INFO_BARREL" ||
  fail "the InfoCallout barrel must export the molecule"

echo "      - checking the profile is documented"
grep -Fq 'Compliance profile backoffice' "$README" ||
  fail "the sites README must document the compliance profile"
grep -Fq 'GET /backoffice/compliance/profile' "$README" ||
  fail "the README must document the compliance read route"
grep -Fq 'POST /backoffice/compliance/profile' "$README" ||
  fail "the README must document the compliance write route"

echo "    backoffice compliance contract is valid"
