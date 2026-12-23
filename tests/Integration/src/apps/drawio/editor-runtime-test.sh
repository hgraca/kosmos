#!/usr/bin/env bash
# requires-cluster: fetches the running editor
# A manifest that points at a missing pod looks the same as a running one; this
# asks the hostname over TLS.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
  echo "DRAWIO RUNTIME TEST FAILED: $1" >&2
  exit 1
}

echo "    - probing the running diagrams.net editor"

URL="https://drawio.talos-cloud.local/"
wait_for_status "$URL" 200 180 ||
  fail "the editor did not answer on $URL — is drawio applied?"

echo "      - checking the editor bundle is the page the drive frames"
body="$(curl -sS --max-time 10 "$URL")" || fail "could not fetch $URL"
grep -qi 'diagrams\.net\|draw\.io' <<<"$body" ||
  fail "the hostname did not answer with the diagrams.net editor"

echo "      - checking the platform headers reach the editor host"
expect_header "$URL" 'strict-transport-security' 'max-age=86400' 'drawio hsts' ||
  fail "the editor must carry the platform HSTS"
expect_header "$URL" 'x-content-type-options' 'nosniff' 'drawio nosniff' ||
  fail "the editor must refuse content sniffing"

echo "    - the diagrams.net editor answers and is framed"
