#!/usr/bin/env bash
# requires-cluster: exercises the running portal's request path
# The request path an anonymous caller can reach, exercised for real.
#
# These are the only assertions in the suite that talk to the running instance
# instead of reading a manifest: a refused request and a refused port are not
# visible in YAML.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
    echo "REQUEST HARDENING TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the request-hardening contract"

SITE="https://talos-cloud.local"
TENANT="https://user1.talos-cloud.local"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

command -v curl >/dev/null 2>&1 || fail "curl is required"

# A Recreate deploy answers 503 meanwhile.
wait_for_status "$SITE/healthz" 200 ||
  fail "the portal did not answer for 3 minutes — is the sites app up?"

status_of() {
    curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$@" 2>/dev/null || true
}

echo "      - signing out is a request, never a navigation"
code="$(status_of "$SITE/logout")"
[ "$code" = "405" ] || fail "a GET to /logout: expected 405, observed $code"
expect_header "$SITE/logout" allow POST "a GET to /logout advertises POST" ||
    fail "a GET to /logout must advertise POST and nothing else"

echo "      - a tenant page cannot sign this site out"
code="$(status_of -X POST -H "Origin: $TENANT" "$SITE/logout")"
[ "$code" = "403" ] || fail "a POST from a tenant origin: expected 403, observed $code"
code="$(status_of -X POST "$SITE/logout")"
[ "$code" = "403" ] || fail "a POST with no origin: expected 403, observed $code"

echo "      - the CMS logout answers a navigation, not a subresource"
code="$(status_of -H 'Sec-Fetch-Dest: image' "$SITE/admin/auth/logout")"
[ "$code" = "403" ] || fail "an image fetch of the CMS logout: expected 403, observed $code"
code="$(status_of -H 'Sec-Fetch-Dest: empty' "$SITE/admin/auth/logout")"
[ "$code" = "403" ] || fail "a fetch of the CMS logout: expected 403, observed $code"
# The allowed case is asserted too: a check that refuses everything also passes a
# refusal-only test, and this is the navigation logout.spec.js drives.
location="$(curl -sS -D - -o /dev/null --max-time 10 \
    -H 'Sec-Fetch-Dest: document' -H 'Sec-Fetch-Site: same-origin' \
    "$SITE/admin/auth/logout" 2>/dev/null | grep -i '^location:' | tr -d '\r' || true)"
case "$location" in
    *"auth.talos-cloud.local/realms/talos-cloud/protocol/openid-connect/logout"*) : ;;
    *) fail "a document navigation of the CMS logout must reach the issuer, observed: ${location:-none}" ;;
esac

echo "      - the backchannel refuses a body above its cap"
head -c 131072 /dev/zero | tr '\0' 'a' >"$SCRATCH/oversized"
code="$(status_of --data-binary "@$SCRATCH/oversized" "$SITE/admin/auth/backchannel")"
[ "$code" = "413" ] || fail "an oversized logout token: expected 413, observed $code"
expect_status "$SITE/healthz" 200 "the process survives one oversized body" ||
    fail "the process must stay up after an oversized body"

echo "      - the anonymous ceiling is concurrent, not sequential"
backchannel="$SITE/admin/auth/backchannel"
# The counter bounds bodies that are *resident*, so the burst has to hold them
# open: an empty POST finishes before a second one starts, and fifty of those
# never overlap at all. A slow upload is what makes them concurrent.
head -c 4096 /dev/zero | tr '\0' 'a' >"$SCRATCH/slow"
export backchannel SCRATCH
# shellcheck disable=SC2016  # the body is expanded by the inner sh, not here
seq 50 | xargs -P 50 -I{} sh -c \
    'curl -sS -o /dev/null -w "%{http_code}\n" --max-time 25 --limit-rate 1k \
        -X POST --data-binary @"$SCRATCH/slow" "$backchannel"' \
    >"$SCRATCH/codes" 2>/dev/null || true
grep -qx '503' "$SCRATCH/codes" ||
    fail "fifty overlapping uploads must trip the in-flight bound at least once"
if grep -qE '^(000|)$' "$SCRATCH/codes"; then
    fail "a post was reset or timed out instead of being refused — the path is not bounded"
fi
expect_status "$SITE/healthz" 200 "the process survives the burst" ||
    fail "the process must stay up after the burst"

echo "      - a stalled request does not take the process with it"
# What this asserts is ours: the process keeps serving while one client dribbles
# a body it never finishes. The server's own `requestTimeout` is what closes the
# connection, and that is Node's guarantee rather than this repository's — a curl
# --limit-rate makes the moment it fires unobservable from here, so asserting on
# it would be asserting the wrong thing.
head -c 4096 /dev/zero | tr '\0' 'a' >"$SCRATCH/stall"
(
  curl -sS -o /dev/null --limit-rate 20 --max-time 20 \
    -H 'content-type: application/x-www-form-urlencoded' \
    --data-binary "@$SCRATCH/stall" "$SITE/admin/auth/backchannel" >/dev/null 2>&1 || true
) &
stalled=$!
expect_status "$SITE/healthz" 200 "the process serves while a request stalls" ||
  fail "the process must keep serving while a request is stalled"
wait "$stalled" 2>/dev/null || true
expect_status "$SITE/healthz" 200 "the process survives a stalled request" ||
  fail "the process must stay up after a stalled request"

echo "      - a tenant page cannot change a visitor's recovery address"
# The origin check runs before the session check, so this answers 403 without a
# cookie — and an address change is the step that leads to an account takeover.
code="$(status_of -X POST -H "Origin: $TENANT" -d 'email=attacker@example.com' "$SITE/account/email")"
[ "$code" = "403" ] || fail "a recovery-address change from a tenant origin: expected 403, observed $code"

echo "      - a tenant page cannot change a visitor's password"
code="$(status_of -X POST -H "Origin: $TENANT" -d 'current=x&password=aaaaaaaaaaaa' "$SITE/account/password")"
[ "$code" = "403" ] || fail "a password change from a tenant origin: expected 403, observed $code"

echo "      - the CMS proxy refuses what the CMS does not call"
code="$(status_of "$SITE/admin/api/repos/talos-cloud/website/hooks")"
[ "$code" = "401" ] || fail "an anonymous hooks call: expected 401, observed $code"

echo "      - the anonymous entry points are throttled"
before="$(kubectl --kubeconfig ".kube/config" -n talos-cloud exec deploy/sites -- \
    ls -1 /data/signup/requests 2>/dev/null | wc -l | tr -d ' ' || true)"
for _ in $(seq 1 6); do
    code="$(status_of -X POST -d 'name=&local=&password=' "$SITE/signup")"
done
[ "$code" = "429" ] || fail "the sixth sign-up from one client: expected 429, observed $code"
after="$(kubectl --kubeconfig ".kube/config" -n talos-cloud exec deploy/sites -- \
    ls -1 /data/signup/requests 2>/dev/null | wc -l | tr -d ' ' || true)"
# The seeder CronJob settles and removes requests throughout the minute, so the
# count can shrink on its own. A refusal must never make it grow.
[ "$after" -le "$before" ] ||
    fail "a refused sign-up wrote to the volume: $before before, $after after"

for path in /login/start /admin/auth/start; do
    for _ in $(seq 1 21); do
        code="$(status_of -I "$SITE$path")"
    done
    [ "$code" = "429" ] || fail "$path past its limit: expected 429, observed $code"
done

echo "request-hardening contract is valid"
