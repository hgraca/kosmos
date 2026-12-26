#!/usr/bin/env bash
# requires-cluster: follows the identity provider's live front door
# The identity provider is not a destination: `auth.talos-cloud.local` leads to the
# portal, its account console is closed, and only the master-realm admin console
# under `/admin/` stays reachable — which admits `admin` alone.
#
# The closed paths are answered by the portal, so the page answering them has to
# be able to load itself: the page and every asset it is built from are read from
# the running cluster, not from the manifest. The manifest read correct while the
# page came back unstyled, and a grep cannot tell those apart.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
  echo "KEYCLOAK INGRESS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the identity-provider front door"

ROUTE="src/apps/keycloak/k8s/ingressroute-account.yaml"
INGRESS="src/apps/keycloak/k8s/ingress.yaml"
# The manifests render the issuer, so the live host is the configured one — the
# Makefile's default when the suite runs without the variable.
# The Makefile derives the default from PLATFORM_NAME, so ask it for the
# resolved value rather than reading the expression out of the file.
issuer="${TALOS_CLOUD_ISSUER:-$(make --no-print-directory --eval='_issuer: ; @printf "%s" "$(TALOS_CLOUD_ISSUER)"' _issuer)}"
IDENTITY="${issuer%/realms/*}"
# `sites` is deployed from a fixed image tag and nothing rebuilds it but `make up`
# and its own build script, so a tree ahead of the running image fails here exactly
# as the defect does. The remedy belongs in the message, not in a runbook.
REMINDER="a deployed image older than the tree looks the same: run src/apps/sites/scripts/build-image.sh and roll the sites deployment"

[ -f "$ROUTE" ] || fail "missing $ROUTE"
[ -f "$INGRESS" ] || fail "missing $INGRESS"

echo "      - checking the bare host leads to the portal, not to an account page"
if ! grep -Fq 'replacement: https://${PLATFORM_DOMAIN}/' "$ROUTE"; then
  fail "auth.talos-cloud.local/ must lead to the portal"
fi
# The host and the console path are the issuer's, rendered — a literal left in
# either file is the drift the refactor removes.
if grep -v '^[[:space:]]*#' "$ROUTE" "$INGRESS" | grep -Fq 'auth.talos-cloud.local'; then
  fail "the identity-provider manifests must render the issuer, not repeat it"
fi
if ! grep -Fq 'PathPrefix(`${TALOS_CLOUD_ISSUER_PREFIX}/realms/${TALOS_CLOUD_ISSUER_REALM}/account`)' "$ROUTE"; then
  fail "the account console must be routed at the issuer's own path"
fi

echo "      - checking the account console is closed to everyone"
for realm in talos-cloud master; do
  # A status alone would pass on the provider's own 404, so the body is what
  # proves which service answered: this wording is the portal's 404 page. A
  # rolling deployment can answer Traefik's own 404 for a moment, so give it
  # a short wait before failing.
  matched=0
  for _ in $(seq 1 30); do
    answer="$(curl -sS --max-time 10 -w '\n%{http_code}' "${IDENTITY}/realms/${realm}/account/" 2>/dev/null || true)"
    status="${answer##*$'\n'}"
    body="${answer%$'\n'*}"
    if [ "$status" = "404" ]; then
      case "$body" in
        *"This page is not part of Talos Cloud."*) matched=1; break ;;
      esac
    fi
    sleep 1
  done
  [ "$status" = "404" ] ||
    fail "the ${realm} realm's account console must answer 404, observed ${status:-no answer} (${REMINDER})"
  [ "$matched" -eq 1 ] ||
    fail "the ${realm} realm's account console is not answered by the portal (${REMINDER})"
done

echo "      - checking the portal's 404 can load every asset it is built from"
page="$(curl -sS --max-time 10 "${IDENTITY}/realms/talos-cloud/account/" 2>/dev/null || true)"
# Every absolute path a <link> or <script> carries — not only the two the route
# names — so an asset the design system adds later fails here until it is routed,
# instead of arriving broken with the suite still green.
assets="$(printf '%s' "$page" \
  | grep -oE '<(link|script)[^>]*>' \
  | grep -oE '(href|src)="/[^"]+"' \
  | sed -E 's/^[a-z]+="//; s/"$//' | sort -u || true)"
# A page linking nothing would let the loop below pass while proving nothing —
# which is the shape the defect hid in.
[ -n "$assets" ] || fail "the portal 404 references no built asset; the check would prove nothing (${REMINDER})"
while read -r asset; do
  [ -n "$asset" ] || continue
  expect_status "${IDENTITY}${asset}" 200 "the portal 404's ${asset} on the identity host" ||
    fail "the portal 404 cannot load ${asset} from auth.talos-cloud.local (${REMINDER})"
done <<< "$assets"

echo "      - checking the admin console still admits the master-realm admin"
if grep -Fq 'PathPrefix(`/admin`' "$ROUTE"; then
  fail "no rule may capture /admin/: it is the only way into keycloak"
fi
if ! grep -Fq 'host: ${TALOS_CLOUD_ISSUER_HOST}' "$INGRESS"; then
  fail "the ingress must keep routing the configured issuer host"
fi
# Absence of a rule is not reachability: the console is the provider's answer, and
# the portal's own 404 arriving instead would satisfy the greps above.
# The redirects are followed, because a 302 is not an answer: one aimed at the
# portal would satisfy a status check while proving nothing about the console.
admin_status="$(curl -sSL --max-time 10 -o /dev/null -w '%{http_code}' "${IDENTITY}/admin/" 2>/dev/null || true)"
admin_where="$(curl -sSL --max-time 10 -o /dev/null -w '%{url_effective}' "${IDENTITY}/admin/" 2>/dev/null || true)"
admin_body="$(curl -sSL --max-time 10 "${IDENTITY}/admin/" 2>/dev/null || true)"
[ "$admin_status" = "200" ] ||
  fail "/admin/ must answer 200 once its redirects are followed, observed ${admin_status:-no answer}"
case "$admin_where" in
  "${IDENTITY}"/*) ;;
  *) fail "/admin/ left the identity host for ${admin_where:-nowhere}" ;;
esac
case "$admin_body" in
  *"This page is not part of Talos Cloud."*) fail "/admin/ is answered by the portal, not the provider" ;;
esac

echo "      - checking the sign-in and protocol endpoints are untouched"
if grep -Eq "PathPrefix\(\`/realms/[^\`]*protocol" "$ROUTE"; then
  fail "no route may capture the protocol endpoints: every client depends on them"
fi
expect_status "${IDENTITY}/realms/talos-cloud/protocol/openid-connect/certs" 200 \
  "the realm's JWKS on the identity host" ||
  fail "the realm's protocol endpoints no longer reach the provider"

echo "    identity-provider front door is valid"
