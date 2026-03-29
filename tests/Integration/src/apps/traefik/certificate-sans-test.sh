#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TRAEFIK CERTIFICATE SANS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating traefik certificate SANs configuration"

MAKEFILE="Makefile"

# Test 1: Makefile exists
echo "      - checking Makefile exists"
if [ ! -f "$MAKEFILE" ]; then
  fail "Makefile does not exist at $MAKEFILE"
fi

makefile_content=$(cat "$MAKEFILE")

# Test 2: certificates target exists in Makefile
echo "      - checking certificates target exists"
if ! grep -q "^certificates:" <<< "$makefile_content"; then
  fail "Makefile does not contain a 'certificates' target"
fi

# Test 3: mkcert command includes wildcard *.kosmos.local
echo "      - checking mkcert command includes wildcard *.kosmos.local"
if ! grep -q '\*\.kosmos\.local' <<< "$makefile_content"; then
  fail "certificates target mkcert command is missing the wildcard SAN '*.kosmos.local'"
fi

# Test 4: mkcert command includes bare domain kosmos.local as a separate SAN
# The bare domain must appear as a standalone argument distinct from the wildcard *.kosmos.local.
# We match a character that is NOT '*' followed by ' kosmos.local', which means
# the token is preceded by a space (not an asterisk), ensuring it is 'kosmos.local' and not '*.kosmos.local'.
echo "      - checking mkcert command includes bare domain kosmos.local as a separate SAN"
if ! grep -qE '[^*] kosmos\.local' <<< "$makefile_content"; then
  fail "certificates target mkcert command is missing the bare domain SAN 'kosmos.local' as a separate argument (wildcard *.kosmos.local does NOT cover the apex domain)"
fi

echo "    - traefik certificate SANs configuration is valid"
