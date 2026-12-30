#!/usr/bin/env bash
# The About page: company info, mission, vision, values, contact form and its
# landing-page footer link.

set -euo pipefail

fail() {
  echo "ABOUT PAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the About page and contact form"

PAGE="src/apps/sites/platform/src/pages/about.astro"
SERVER="src/apps/sites/server.js"
RATE="src/apps/sites/ratelimit.js"
INDEX="src/apps/sites/platform/src/pages/index.astro"
TEXTAREA="src/design-system/components/atoms/TextArea/TextArea.astro"
BARREL="src/design-system/components/atoms/TextArea/index.ts"

for f in "$PAGE" "$SERVER" "$RATE" "$INDEX" "$TEXTAREA" "$BARREL"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the page content and design-system composition"
grep -Fq "from '@design-system/components/templates/BaseLayoutWithHeader'" "$PAGE" ||
  fail "About must use the portal layout"
for component in Container Card Button TextField TextArea Notice Link; do
  grep -Fq "$component" "$PAGE" || fail "About must use the design-system $component"
done
for marker in 'About Talos Cloud' 'The company' 'Mission' 'Vision' 'Values' 'Contact us'; do
  grep -Fq "$marker" "$PAGE" || fail "About page is missing: $marker"
done
grep -Fq 'IMPRINT' "$PAGE" || fail "About page must read the company details"
grep -Fq 'CONTROLLER_CONTACT' "$PAGE" ||
  fail "About page must use the configured contact address"
grep -Fq 'action="/contact"' "$PAGE" || fail "the contact form must post to /contact"
grep -Fq 'name="message"' "$PAGE" || fail "the contact form needs a message field"

echo "      - checking the contact route sends email safely"
grep -Fq "url.pathname === '/contact'" "$SERVER" ||
  fail "the server must serve the contact route"
grep -Fq 'trustedWriteOrigin(req, host)' "$SERVER" ||
  fail "the contact route must check the origin"
grep -Fq 'CONTACT_LIMIT' "$SERVER" || fail "the contact route must be throttled"
grep -Fq 'sendMail(CONTROLLER_CONTACT' "$SERVER" ||
  fail "the contact route must mail the company address"
grep -Fq 'procEnv.PUBLIC_CONTROLLER_CONTACT' \
  src/apps/sites/platform/src/legal/contact.mjs ||
  fail "the contact module must resolve the same address in build and runtime"
grep -Fq 'readForm(req, 65536)' "$SERVER" ||
  fail "the contact form must admit percent-encoded unicode messages"
grep -Fq 'encodeSubject(headerValue(subject))' src/apps/sites/mail.js ||
  fail "mail subjects must be RFC 2047 encoded when non-ASCII"
grep -Fq "PUBLIC_CONTROLLER_CONTACT', value: process.env.PUBLIC_CONTROLLER_CONTACT" \
  src/apps/sites/sync.js ||
  fail "the builder Job must carry the controller contact address"
grep -Fq 'name: PUBLIC_CONTROLLER_CONTACT' src/apps/sites/k8s/sites.yaml ||
  fail "the sites Deployment must receive the contact address"
grep -Fq 'name: PUBLIC_CONTROLLER_CONTACT' src/apps/sites/k8s/sync.yaml ||
  fail "the sync Deployment must receive the contact address"
grep -Fq 'hallo@talos-cloud.eu' gitops/local/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the local GitOps overlay must resolve the contact address"
grep -Fq 'PUBLIC_CONTROLLER_CONTACT=hallo@talos-cloud.eu' .env.dist ||
  fail ".env.dist must declare the default contact address"

echo "      - checking the executable contact route test exists"
[ -f src/apps/sites/test/contact.test.js ] ||
  fail "the contact route needs an executable test"
for marker in 'a valid message is delivered' 'a foreign origin is refused' \
  'the sixth message in a minute' 'CRLF in the name' '4,000-character non-ASCII'; do
  grep -Fq "$marker" src/apps/sites/test/contact.test.js ||
    fail "the contact route test is missing: $marker"
done
grep -Fq 'escape(' "$SERVER" || fail "contact html must be escaped"
grep -Fq "replace(/[\\r\\n]+/g, ' ')" "$SERVER" ||
  fail "header fields must be flattened against injection"
grep -Fq 'const CONTACT_LIMIT =' "$RATE" || fail "ratelimit must export CONTACT_LIMIT"
grep -Fq 'CONTACT_LIMIT,' "$RATE" || fail "ratelimit must export CONTACT_LIMIT"

echo "      - checking the landing-page footer links to /about"
grep -Fq '<li><Link href="/about">About</Link></li>' "$INDEX" ||
  fail "the landing page footer must link the About page"

echo "      - checking the TextArea atom is in the design system"
grep -Fq 'export { default as TextArea }' "$BARREL" ||
  fail "TextArea barrel must export the atom"
grep -Fq '<textarea' "$TEXTAREA" || fail "TextArea must render a textarea"
grep -Fq 'class="field mt-1"' "$TEXTAREA" ||
  fail "TextArea must use the shared field utility"

echo "    About page contract is valid"
