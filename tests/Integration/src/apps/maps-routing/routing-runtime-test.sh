#!/usr/bin/env bash
# requires-cluster: calls the running routing engines over TLS
# A configured routing URL is not a working engine; this asks each profile for a
# real route through Traefik.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
  echo "MAPS ROUTING RUNTIME TEST FAILED: $1" >&2
  exit 1
}

echo "    - probing the running OSRM engines"

# Dam Square to Amsterdam Centraal: an Amsterdam route every profile can take.
COORDS="4.8952,52.3702;4.9041,52.3676"

for profile in car bicycle foot; do
  URL="https://routing.talos-cloud.local/route/v1/${profile}/${COORDS}?overview=false"
  wait_for_status "$URL" 200 180 ||
    fail "the ${profile} engine did not answer — is maps-routing applied?"
  response="$(curl -sS --max-time 10 "$URL")" || fail "could not fetch $URL"
  jq -e '.code == "Ok" and (.routes | length) > 0' <<<"$response" >/dev/null ||
    fail "the ${profile} engine did not return a route: $response"
done

echo "      - checking the browser may call the engine cross-origin"
headers="$(curl -sS -D - -o /dev/null --max-time 10 \
  "https://routing.talos-cloud.local/route/v1/car/${COORDS}?overview=false")" ||
  fail "could not read the routing response headers"
grep -qi '^access-control-allow-origin: \*' <<<"$headers" ||
  fail "the routing engine must allow the drive's origin to call it"

echo "      - checking the platform headers reach the routing host"
if ! curl -sS -D - -o /dev/null --max-time 10 \
  "https://routing.talos-cloud.local/route/v1/car/${COORDS}?overview=false" 2>/dev/null |
  grep -qi '^strict-transport-security: max-age=86400'; then
  fail "the routing host must carry the platform HSTS"
fi

echo "    - the OSRM engines answer for all three profiles"
