#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK LOGIN REDIRECT FLOW TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik login redirect flow availability"

AUTHENTIK_BASE_URL="${AUTHENTIK_BASE_URL:-https://authentik.kosmos.local}"
AUTHENTIK_ROOT_URL="${AUTHENTIK_BASE_URL%/}/"

echo "      - requesting unauthenticated root URL"
root_headers="$(curl -k -sS -D - -o /dev/null "$AUTHENTIK_ROOT_URL")" || fail "Unable to reach $AUTHENTIK_ROOT_URL"

root_status="$(printf '%s\n' "$root_headers" | awk '/^HTTP\// {status=$2} END {print status}')"
if [ -z "$root_status" ]; then
  fail "Could not determine HTTP status for $AUTHENTIK_ROOT_URL"
fi

if [ "$root_status" -lt 300 ] || [ "$root_status" -ge 400 ]; then
  fail "Expected unauthenticated root request to redirect (3xx), got HTTP $root_status"
fi

redirect_location="$(printf '%s\n' "$root_headers" | awk 'BEGIN {IGNORECASE=1} /^location:[[:space:]]*/ {value=$0; sub(/^location:[[:space:]]*/, "", value); sub(/\r$/, "", value); print value; exit}')"
if [ -z "$redirect_location" ]; then
  fail "Root response did not include a Location header"
fi

case "$redirect_location" in
  http://*|https://*) redirect_url="$redirect_location" ;;
  /*) redirect_url="${AUTHENTIK_BASE_URL%/}${redirect_location}" ;;
  *) redirect_url="${AUTHENTIK_BASE_URL%/}/$redirect_location" ;;
esac

echo "      - requesting redirect target $redirect_url"
redirect_response="$(curl -k -sS -D - "$redirect_url")" || fail "Unable to fetch redirect target: $redirect_url"

redirect_status="$(printf '%s\n' "$redirect_response" | awk '/^HTTP\// {status=$2} END {print status}')"
if [ -z "$redirect_status" ]; then
  fail "Could not determine HTTP status for redirect target"
fi

if [ "$redirect_status" = "404" ]; then
  fail "Redirect target returns HTTP 404"
fi

if [[ "$redirect_response" == *"Not Found"* ]]; then
  fail "Redirect target renders a Not Found page"
fi

echo "    - authentik login redirect flow availability is valid"
