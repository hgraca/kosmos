#!/usr/bin/env bash
# The platform administrator's backoffice: UUIDv7 voucher codes kept in
# talos-cloud-core, minted and queried only through the talos-cloud-admins group.

set -euo pipefail

fail() {
  echo "BACKOFFICE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the backoffice voucher contract"

SERVER="src/apps/sites/server.js"
VOUCHERS="src/apps/sites/vouchers.js"
UUID="src/apps/sites/uuidv7.js"
DOCKER="src/apps/sites/Dockerfile"
UNIT_UUID="src/apps/sites/test/uuidv7.test.js"
UNIT_VOUCHERS="src/apps/sites/test/vouchers.test.js"
PAGE="src/apps/sites/platform/src/pages/backoffice/index.astro"
LAYOUT="src/design-system/components/templates/BackofficeLayout/BackofficeLayout.astro"
SELECT="src/design-system/components/atoms/Select/Select.astro"

for f in "$SERVER" "$VOUCHERS" "$UUID" "$DOCKER" "$UNIT_UUID" "$UNIT_VOUCHERS" \
  "$PAGE" "$LAYOUT" "$SELECT"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the voucher table keeps the code and its use"
grep -Fq 'CREATE TABLE IF NOT EXISTS vouchers' "$VOUCHERS" ||
  fail "vouchers needs its table"
grep -Fq 'id uuid PRIMARY KEY' "$VOUCHERS" ||
  fail "the code is the primary key"
grep -Fq 'created_at timestamptz NOT NULL DEFAULT now()' "$VOUCHERS" ||
  fail "the row must keep its creation date"
grep -Fq 'used_at timestamptz' "$VOUCHERS" ||
  fail "a voucher must record when it was spent"
grep -Fq 'used_by uuid' "$VOUCHERS" ||
  fail "a voucher must record which user id spent it"
grep -Fq 'CREATE INDEX IF NOT EXISTS vouchers_used_by_idx' "$VOUCHERS" ||
  fail "the user id filter needs its index"

echo "      - checking codes are UUIDv7 and a batch is one statement"
grep -Fq 'bytes[6] = (bytes[6] & 0x0f) | 0x70;' "$UUID" ||
  fail "UUIDv7 must stamp the version nibble"
grep -Fq 'bytes[8] = (bytes[8] & 0x3f) | 0x80;' "$UUID" ||
  fail "UUIDv7 must stamp the RFC variant bits"
grep -Fq 'unnest($1::uuid[])' "$VOUCHERS" ||
  fail "a batch must be inserted in one statement"
grep -Fq 'const MAX_BATCH = 1000;' "$VOUCHERS" ||
  fail "the batch size must stay bounded"
grep -Fq 'const DEFAULT_PAGE_SIZE = 30;' "$VOUCHERS" ||
  fail "a query must page thirty rows by default"
grep -Fq 'ORDER BY id DESC' "$VOUCHERS" ||
  fail "the list must show the newest codes first"
grep -Fq 'LIMIT $' "$VOUCHERS" || grep -Eq 'LIMIT \$\{' "$VOUCHERS" ||
  fail "the query must limit its page"

echo "      - checking the routes belong to the talos-cloud-admins group"
grep -Fq "const ADMIN_GROUP = process.env.ADMIN_GROUP || 'talos-cloud-admins'" "$SERVER" ||
  fail "the admin group must be the one the realm names"
grep -Fq "url.pathname === '/backoffice/vouchers'" "$SERVER" ||
  fail "the portal must serve the voucher backoffice routes"
grep -Fq 'if (!isAdmin(session))' "$SERVER" ||
  fail "every backoffice route must refuse a member"
grep -Fq 'administrators only' "$SERVER" ||
  fail "a member must get a 403, not a silent empty list"
grep -Fq 'VOUCHER_LIMIT' "$SERVER" ||
  fail "minting must be rate-limited"
grep -Fq 'createVouchers(pool, checked.count)' "$SERVER" ||
  fail "the create route must go through the voucher store"
grep -Fq 'listVouchers(pool,' "$SERVER" ||
  fail "the query route must go through the voucher store"
grep -Fq 'VOUCHER_FILTER_ERRORS' "$SERVER" ||
  fail "a bad filter must answer a sentence, not a bare key"
grep -Fq 'const CORE_DB_ON =' "$SERVER" ||
  fail "the core database must be gated for previews"

echo "      - checking the image ships the store"
grep -Fq 'vouchers.js' "$DOCKER" || fail "the image must copy vouchers.js"
grep -Fq 'uuidv7.js' "$DOCKER" || fail "the image must copy uuidv7.js"

echo "      - checking the page has the left rail and the voucher controls"
grep -Fq "from '@design-system/components/templates/BackofficeLayout'" "$PAGE" ||
  fail "the backoffice page must use the backoffice layout"
grep -Fq '<BackofficeLayout' "$PAGE" ||
  fail "the backoffice page must render the backoffice layout"
grep -Fq "label: 'Vouchers'" "$PAGE" ||
  fail "the left rail must carry the Vouchers section"
grep -Fq "href: '/backoffice'" "$PAGE" ||
  fail "the left rail must link to the backoffice root"
grep -Fq 'action="/backoffice/vouchers"' "$PAGE" ||
  fail "the forms must target the voucher routes"
for component in TextField Select Button Card Notice Code; do
  grep -Fq "$component" "$PAGE" || fail "the page must use the design-system $component"
done
grep -Fq 'name="count"' "$PAGE" || fail "the create form must ask for a count"
grep -Fq 'name="id"' "$PAGE" || fail "the query form must filter by voucher id"
grep -Fq 'name="userId"' "$PAGE" || fail "the query form must filter by user id"
grep -Fq 'name="state"' "$PAGE" || fail "the query form must filter by state"
grep -Fq "value: 'used'" "$PAGE" ||
  fail "the state filter must offer used"
grep -Fq "value: 'unused'" "$PAGE" ||
  fail "the state filter must offer not used"
grep -Fq 'data-prev' "$PAGE" || fail "the results need a previous-page control"
grep -Fq 'data-next' "$PAGE" || fail "the results need a next-page control"
grep -Fq 'watchSession' "$PAGE" || fail "the page must follow the portal session"
grep -Fq 'session.admin' "$PAGE" || fail "the page must refuse non-admins"
grep -Fq 'clearVouchers()' "$PAGE" ||
  fail "the page must wipe voucher data when the session changes or ends"
grep -Fq 'currentLogin' "$PAGE" ||
  fail "the page must notice when a different administrator signs in"
grep -Fq 'generation !== clearance' "$PAGE" ||
  fail "a create response must be discarded after the session changes"
grep -Fq 'fetch(`/backoffice/vouchers' "$PAGE" ||
  fail "the page must query the voucher route"

echo "    backoffice voucher contract is valid"
