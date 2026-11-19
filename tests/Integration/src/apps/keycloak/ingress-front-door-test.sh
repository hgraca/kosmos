#!/usr/bin/env bash
# The identity provider is not a destination: `auth.kosmos.local` leads to the
# portal, its account console is closed, and only the master-realm admin console
# under `/admin/` stays reachable — which admits `admin` alone.

set -euo pipefail

fail() {
  echo "KEYCLOAK INGRESS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the identity-provider front door"

ROUTE="src/apps/keycloak/k8s/ingressroute-account.yaml"
INGRESS="src/apps/keycloak/k8s/ingress.yaml"

[ -f "$ROUTE" ] || fail "missing $ROUTE"
[ -f "$INGRESS" ] || fail "missing $INGRESS"

echo "      - checking the bare host leads to the portal, not to an account page"
if ! grep -Fq 'replacement: https://kosmos.local/' "$ROUTE"; then
  fail "auth.kosmos.local/ must lead to the portal"
fi
if grep -Fq '/realms/kosmos/account/' "$ROUTE"; then
  fail "auth.kosmos.local/ must not send anyone to the account console"
fi

echo "      - checking the account console is closed to everyone"
for realm in kosmos master; do
  if ! grep -Fq "PathPrefix(\`/realms/${realm}/account\`)" "$ROUTE"; then
    fail "the ${realm} realm's account console must be answered by the portal"
  fi
done
if ! awk '/PathPrefix\(`\/realms\/kosmos\/account`\)/,/port: 8080/' "$ROUTE" | grep -Fq 'name: sites'; then
  fail "the account console paths must be answered by the sites service, not by keycloak"
fi

echo "      - checking the admin console still admits the master-realm admin"
if grep -Fq 'PathPrefix(`/admin`' "$ROUTE"; then
  fail "/admin/ is the only way into keycloak and must stay reachable"
fi
if ! grep -Fq 'host: auth.kosmos.local' "$INGRESS"; then
  fail "the ingress for auth.kosmos.local must keep routing the provider itself"
fi

echo "      - checking the sign-in and protocol endpoints are untouched"
if grep -Eq "PathPrefix\(\`/realms/[^\`]*protocol" "$ROUTE"; then
  fail "no route may capture the protocol endpoints: every client depends on them"
fi

echo "    identity-provider front door is valid"
