#!/usr/bin/env bash
# requires-cluster: posts the landing page form to the running portal
# The tester sign-up end to end: the form answers, the row lands in talos-cloud-core
# with its creation date, a repeat keeps one row, and a bad address stores none.

set -euo pipefail

fail() {
    echo "TESTER SIGN-UP ROUTE TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the running tester sign-up route"

SITE="https://talos-cloud.local"
KUBECTL=(kubectl --kubeconfig ".kube/config")
EMAIL="tester.$(date +%s)@example.com"

command -v curl >/dev/null 2>&1 || fail "curl is required"

psql_core() {
    "${KUBECTL[@]}" -n talos-cloud exec -i statefulset/postgresql -- \
        psql -U postgres -d talos-cloud-core -v ON_ERROR_STOP=1 -tAc "$1"
}

cleanup() {
    psql_core "DELETE FROM tester_signups WHERE email = '${EMAIL}';" >/dev/null 2>&1 || true
}
trap cleanup EXIT

curl -sS -o /dev/null --max-time 10 "$SITE/healthz" >/dev/null 2>&1 ||
    fail "the portal did not answer — is the sites app up?"

availability="$(curl -sS --max-time 10 "$SITE/tester-signups/availability" 2>/dev/null || true)"
case "$availability" in
    *'"available":true'*) : ;;
    *) fail "the main instance must offer the tester sign-up, observed: ${availability:-none}" ;;
esac

post_tester() {
    local email="$1"
    curl -sS -D - -o /dev/null --max-time 15 -X POST \
        -H "Origin: ${SITE}" \
        --data-urlencode "email=${email}" \
        --data-urlencode "consent=on" "$SITE/tester-signups" 2>/dev/null
}

echo "      - checking a valid address is stored with a creation date"
headers="$(post_tester "$EMAIL")"
location="$(printf '%s\n' "$headers" | grep -i '^location:' | tr -d '\r' || true)"
case "$location" in
    *'/?tester=joined#tester'*) : ;;
    *) fail "a valid sign-up must answer 303 to the joined state, observed: ${location:-none}" ;;
esac
row="$(psql_core "SELECT email || '|' || (created_at IS NOT NULL)::text || '|' || (created_at > now() - interval '1 hour')::text FROM tester_signups WHERE email = '${EMAIL}';")"
[ "$row" = "${EMAIL}|true|true" ] ||
    fail "the sign-up row must be in talos-cloud-core with its creation date, observed: ${row:-none}"
consent="$(psql_core "SELECT (consent_at IS NOT NULL)::text || '|' || (consent_version IS NOT NULL AND consent_version <> '')::text FROM tester_signups WHERE email = '${EMAIL}';")"
[ "$consent" = "true|true" ] ||
    fail "the sign-up row must record its consent proof, observed: ${consent:-none}"

echo "      - checking a repeat sign-up keeps one row"
post_tester "$EMAIL" >/dev/null
count="$(psql_core "SELECT count(*) FROM tester_signups WHERE email = '${EMAIL}';")"
[ "$count" = "1" ] || fail "a repeat sign-up must leave one row, observed $count"

echo "      - checking a malformed address stores nothing"
bad="not-an-address-$(date +%s)"
headers="$(post_tester "$bad")"
location="$(printf '%s\n' "$headers" | grep -i '^location:' | tr -d '\r' || true)"
case "$location" in
    *'/?tester=invalid#tester'*) : ;;
    *) fail "a malformed sign-up must answer 303 to the invalid state, observed: ${location:-none}" ;;
esac
rows="$(psql_core "SELECT count(*) FROM tester_signups WHERE email = '${bad}';")"
[ "$rows" = "0" ] || fail "a malformed address must not be stored, observed $rows row(s)"

echo "    tester sign-up route is valid"
