#!/usr/bin/env bash
# Signing out ends the provider session without a browser.
#
# The service is exercised for real against a stub provider; the wiring around it
# is a contract, because a worktree has no realm to ask.

set -euo pipefail

fail() {
    echo "SITE SESSIONS TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the session service contract"

SESSIONS="src/apps/sites/sessions.js"
SERVER="src/apps/sites/server.js"
HEADER="src/design-system/components/molecules/SiteHeader/SiteHeader.astro"
MANIFEST="src/apps/sites/k8s/sessions.yaml"
SITES="src/apps/sites/k8s/sites.yaml"
POLICY="src/apps/sites/k8s/network-policy.yaml"
SEED="src/scripts/seed-platform.sh"

for f in "$SESSIONS" "$SERVER" "$HEADER" "$MANIFEST" "$SITES" "$POLICY" "$SEED"; do
    [ -f "$f" ] || fail "missing $f"
done
for f in "$SESSIONS" "$SERVER"; do node --check "$f" || fail "$f does not parse"; done

echo "      - checking the portal ends the provider session itself"
if ! grep -Fq "req.method === 'POST'" "$SERVER"; then
    fail "signing out must be a request, not a navigation"
fi
if ! grep -Fq "SESSIONS_URL}/sessions/" "$SERVER"; then
    fail "the server must ask the session service to end the provider session"
fi
if ! grep -Fq "const SESSIONS_URL = process.env.SESSIONS_URL" "$SERVER"; then
    fail "the address must be declared, not assumed"
fi
if ! grep -Fq "const SESSIONS_TOKEN = process.env.SESSIONS_TOKEN" "$SERVER"; then
    fail "the bearer must be declared, not assumed"
fi
if ! grep -Fq "clearCookie(host)" "$SERVER"; then
    fail "the portal's own session must be cleared at the same time"
fi

echo "      - checking the portal reports the recovery address too"
# The realm's username is the address Kosmos issued; `email` is the person's own,
# and the account page shows it as the recovery address.
if ! grep -Fq "email: session.email" "$SERVER"; then
    fail "the portal session must report the realm's email attribute"
fi

echo "      - checking the recovery address is written, not the login"
# The attribute a member owns is `email`. The address Kosmos issued is the
# username, and nothing here may write it.
if ! grep -Fq '\/accounts\/' "$SESSIONS"; then
    fail "the service must serve the account attribute the portal writes"
fi
if ! grep -Fq '${ADMIN}/users/' "$SESSIONS"; then
    fail "the address must be written through the admin API"
fi
if ! grep -Fq 'JSON.stringify({ email })' "$SESSIONS"; then
    fail "only the email attribute may be written"
fi

echo "      - checking the page never leaves, and never opens a window"
if ! grep -Fq "fetch('/logout', { method: 'POST' })" "$HEADER"; then
    fail "the header must sign out with a request"
fi
if grep -Fq "window.open('/logout'" "$HEADER"; then
    fail "the header must not open a window for signing out"
fi
if ! grep -Fq "frame.src = '/sso/signout'" "$HEADER"; then
    fail "the proxies' sessions end in the front-channel frame"
fi
if grep -Fq "window.location.assign('/logout')" "$HEADER"; then
    fail "a GET to /logout ends nothing, so the page must not ask for one"
fi
if ! grep -Fq "answer.logout_url" "$HEADER"; then
    fail "a refusal must follow the URL the server named"
fi
if ! grep -Fq "show(true)" "$HEADER"; then
    fail "a refusal must leave the sign-out control visible"
fi

echo "      - the portal session cannot outlive the realm's"
ttl="$(grep -oE 'const TOKEN_TTL_MS = [0-9]+ \* 60 \* 1000' "$SERVER" | grep -oE '^const TOKEN_TTL_MS = [0-9]+' | grep -oE '[0-9]+$')"
if [ -z "$ttl" ] || [ "$ttl" -gt 30 ]; then
    fail "TOKEN_TTL_MS must be 30 minutes or less: the realm idles a session out at 1800s"
fi

echo "      - arming a second factor never touches a secret"
if ! grep -Fq "CONFIGURE_TOTP" "$SESSIONS"; then
    fail "the session service must arm the provider's own TOTP enrolment"
fi
if ! grep -Fq "/second-factor" "$SESSIONS"; then
    fail "the session service must expose the second-factor route the portal calls"
fi
if ! grep -Fq "/account/second-factor" "$SERVER"; then
    fail "the portal must expose the second-factor route"
fi
if ! grep -Fq "trustedWriteOrigin" "$SERVER"; then
    fail "a write the cookie authorises must check where it came from"
fi

echo "      - checking the service holds the narrow credential alone"
grep -Fq "serviceAccountsEnabled" "$SEED" || fail "the service needs its own client"
grep -Fq "manage-users" "$SEED" || fail "it needs the role that ends a session"
grep -Fq "clientId: \"sites-sessions\"" "$SEED" || fail "the client must be named"
if grep -Fq "KC_SESSIONS_CLIENT_SECRET" "$SITES"; then
    fail "the portal must not hold the provider credential"
fi
grep -Fq "sites-sessions" "$SITES" || fail "the portal needs the service's address"

echo "      - checking only the portal reaches it"
grep -Fq "app.kubernetes.io/name: sites-sessions" "$POLICY" || fail "the service needs a policy"
grep -Fq "port: 8090" "$POLICY" || fail "the policy must name its port"
grep -Fq "kind: Service" "$MANIFEST" || fail "the service needs a Service"

echo "      - ending a session, against a stub provider"
sandbox="$(mktemp -d)"
cleanup() {
    if [ -n "${stub_pid:-}" ]; then kill "$stub_pid" 2>/dev/null || true; fi
    if [ -n "${sessions_pid:-}" ]; then kill "$sessions_pid" 2>/dev/null || true; fi
    rm -rf "$sandbox"
}
trap cleanup EXIT

cat >"$sandbox/stub.js" <<'JS'
const http = require('node:http');
const fs = require('node:fs');
const file = process.argv[2];
http
  .createServer((req, res) => {
    if (req.url.endsWith('/protocol/openid-connect/token')) {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ access_token: 'admin-token', expires_in: 60 }));
      return;
    }
    if (req.method === 'DELETE' && req.url.startsWith('/admin/realms/kosmos/sessions/')) {
      if (req.headers.authorization !== 'Bearer admin-token') {
        res.writeHead(401).end();
        return;
      }
      fs.appendFileSync(file, `${req.url.split('/').pop()}\n`);
      res.writeHead(204).end();
      return;
    }
    res.writeHead(404).end();
  })
  .listen(18095, '127.0.0.1');
JS
node "$sandbox/stub.js" "$sandbox/seen" &
stub_pid=$!

KC_ISSUER="http://127.0.0.1:18095/realms/kosmos" \
    KC_SESSIONS_CLIENT_ID=sites-sessions KC_SESSIONS_CLIENT_SECRET=secret \
    SESSIONS_TOKEN=let-me-in PORT=18096 node "$SESSIONS" >"$sandbox/sessions.log" 2>&1 &
sessions_pid=$!

for _ in $(seq 1 40); do
    curl -sf "http://127.0.0.1:18096/healthz" >/dev/null 2>&1 && break
    sleep 0.25
done
curl -sf "http://127.0.0.1:18096/healthz" >/dev/null 2>&1 ||
    fail "the service never answered: $(cat "$sandbox/sessions.log")"

code="$(curl -s -o /dev/null -w '%{http_code}' -X DELETE \
    -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/sessions/abc-123")"
[ "$code" = "204" ] || fail "a valid request must end the session, got ${code}"
grep -qx 'abc-123' "$sandbox/seen" || fail "the session id never reached the provider"

code="$(curl -s -o /dev/null -w '%{http_code}' -X DELETE \
    -H 'Authorization: Bearer wrong' "http://127.0.0.1:18096/sessions/abc-123")"
[ "$code" = "401" ] || fail "a wrong bearer must be refused, got ${code}"

echo "    session service contract is valid"
