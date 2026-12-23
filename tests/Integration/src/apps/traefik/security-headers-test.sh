#!/usr/bin/env bash
# requires-cluster: asserts the response headers on the wire
# The platform's response headers, asserted on the wire — a middleware that sets
# nothing looks exactly like a middleware that was never attached.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
  echo "SECURITY HEADERS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the platform's response headers"

SITE="https://talos-cloud.local"
PORTAL="$SITE/"
FORGE="https://git.talos-cloud.local/"
IDP="https://auth.talos-cloud.local/realms/talos-cloud/protocol/openid-connect/auth"

command -v curl >/dev/null 2>&1 || fail "curl is required"

# The seeder rolls sites; a Recreate deploy has no
# second replica, so wait for the portal to serve.
wait_for_status "$SITE/healthz" 200 ||
  fail "the portal did not answer for 3 minutes — is the sites app up?"

echo "      - checking the portal answers with the platform's headers"
expect_header "$PORTAL" 'strict-transport-security' 'max-age=86400' 'portal hsts' ||
  fail "the portal must carry a one-day HSTS"
expect_header "$PORTAL" 'x-content-type-options' 'nosniff' 'portal nosniff' ||
  fail "the portal must refuse content sniffing"
expect_header "$PORTAL" 'referrer-policy' 'no-referrer' 'portal referrer' ||
  fail "the portal must not leak the referrer"
if ! curl -sS -D - -o /dev/null --max-time 10 "$PORTAL" 2>/dev/null \
  | grep -i '^content-security-policy:' | grep -qi "frame-ancestors" ; then
  fail "the portal must express its framing policy as frame-ancestors, which single logout needs"
fi
# A wildcard would let any tenant page frame the portal for clickjacking; only the
# provider frames us, for its front-channel sign-out.
if curl -sS -D - -o /dev/null --max-time 10 "$PORTAL" 2>/dev/null \
  | grep -i '^content-security-policy:' | grep -q '\*'; then
  fail "the portal's frame-ancestors must name its framers, never a wildcard over every tenant site"
fi

echo "      - checking the forge gained the headers and kept its own framing"
expect_header "$FORGE" 'strict-transport-security' '' 'forge hsts' ||
  fail "the forge must carry HSTS"
expect_header "$FORGE" 'x-content-type-options' 'nosniff' 'forge nosniff' ||
  fail "the forge must refuse content sniffing"
expect_header "$FORGE" 'referrer-policy' 'no-referrer' 'forge referrer' ||
  fail "the forge must not leak the referrer"
expect_header "$FORGE" 'x-frame-options' 'SAMEORIGIN' 'forge framing' ||
  fail "the forge's own X-Frame-Options must survive — a frame-ancestors from us would loosen it"

echo "      - checking the identity provider was not weakened"
# This is the assertion that keeps the headers off the entrypoint. Attaching them
# there would replace these three values with weaker ones, and the case would pass
# a presence-only test while losing exactly what protects the provider.
expect_header "$IDP" 'strict-transport-security' 'max-age=31536000; includeSubDomains' \
  'idp hsts' || fail "the provider's year-long HSTS must not be replaced by a shorter one"
expect_header "$IDP" 'referrer-policy' 'no-referrer' 'idp referrer' ||
  fail "the provider's referrer policy must not be loosened"
if ! curl -sS -D - -o /dev/null --max-time 10 "$IDP" 2>/dev/null \
  | grep -i '^content-security-policy:' | grep -qi "object-src" ; then
  fail "the provider's own CSP must survive: an entrypoint policy would drop object-src"
fi

echo "    - platform response headers are valid"
