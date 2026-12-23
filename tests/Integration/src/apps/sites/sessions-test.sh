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

# A spawn that must not be able to listen forever. `timeout` is GNU coreutils
# and absent from stock macOS/BSD, so the bound is optional, not a dependency.
run_bounded() {
    if command -v timeout >/dev/null 2>&1; then
        timeout 10 "$@"
    else
        "$@"
    fi
}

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
for f in "$MANIFEST" "$SITES"; do
    if ! grep -A1 'name: KC_ISSUER' "$f" | grep -Fq 'value: ${TALOS_CLOUD_ISSUER}'; then
        fail "$f must bind KC_ISSUER to TALOS_CLOUD_ISSUER"
    fi
done
for f in "$SESSIONS" "$SERVER"; do
    if grep -Fq 'auth.talos-cloud.local/realms' "$f"; then
        fail "$f must not carry a second copy of the issuer"
    fi
done
if ! grep -Fq "clearCookie(host)" "$SERVER"; then
    fail "the portal's own session must be cleared at the same time"
fi

echo "      - checking the portal reports the recovery address too"
# The realm's username is the address Talos Cloud issued; `email` is the person's own,
# and the account page shows it as the recovery address.
if ! grep -Fq "email: session.email" "$SERVER"; then
    fail "the portal session must report the realm's email attribute"
fi

echo "      - checking the recovery address is written, not the login"
# The attribute a member owns is `email`. The address Talos Cloud issued is the
# username, and nothing here may write it.
if ! grep -Fq '\/accounts\/' "$SESSIONS"; then
    fail "the service must serve the account attribute the portal writes"
fi
if ! grep -Fq '${ADMIN}/users/' "$SESSIONS"; then
    fail "the address must be written through the admin API"
fi
if ! grep -Fq 'JSON.stringify({ email })' "$SESSIONS"; then
    fail "the recovery-address write must carry the email attribute alone"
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

echo "      - the second factor stays the provider's own action"
grep -Fq "CONFIGURE_TOTP" "$SESSIONS" ||
    fail "the session service must arm the provider's required action"
grep -Fq "/second-factor" "$SESSIONS" ||
    fail "the session service must serve the second-factor route"
grep -Fq "/account/second-factor/cancel" "$SERVER" ||
    fail "the portal must expose the cancel cleanup route"
grep -Fq "armSecondFactor(session.sub, flowId, expiresAt)" "$SERVER" ||
    fail "the portal must arm the action for the flow subject"
grep -Fq "secondFactorState(expectedSub)" "$SERVER" ||
    fail "the callback must verify the enrolled credentials"
if grep -Fq "target.searchParams.set('kc_action'" "$SERVER"; then
    fail "the provider must not run an action unbound to the subject"
fi

echo "      - checking the service holds the narrow credential alone"
grep -Fq "serviceAccountsEnabled" "$SEED" || fail "the service needs its own client"
grep -Fq "manage-users" "$SEED" || fail "it needs the role that ends a session"
grep -Fq "clientId: \"sites-sessions\"" "$SEED" || fail "the client must be named"
if grep -Fq "KC_SESSIONS_CLIENT_SECRET" "$SITES"; then
    fail "the portal must not hold the provider credential"
fi
grep -Fq "sites-sessions" "$SITES" || fail "the portal needs the service's address"

echo "      - checking the seeder reconciles the password grant on an existing realm"
grep -Fq "directAccessGrantsEnabled" "$SEED" ||
    fail "the seeder must switch the password grant on for the sessions client"
grep -Fq "could not read the sessions client" "$SEED" ||
    fail "a failed client read must be reported, not assumed off"

echo "      - checking only the portal reaches it"
grep -Fq "app.kubernetes.io/name: sites-sessions" "$POLICY" || fail "the service needs a policy"
grep -Fq "port: 8090" "$POLICY" || fail "the policy must name its port"
grep -Fq "kind: Service" "$MANIFEST" || fail "the service needs a Service"

echo "      - refusing to start with a malformed issuer"
for f in "$SESSIONS" "$SERVER"; do
    if KC_ISSUER= node "$f" >/dev/null 2>&1; then
        fail "$f must refuse to boot without KC_ISSUER, not guess a realm"
    fi
    # A set-but-malformed value must name the variable, not throw a bare
    # TypeError from URL parsing.
    if out="$(KC_ISSUER=not-a-url node "$f" 2>&1)"; then
        fail "$f must refuse a KC_ISSUER that is not a URL"
    fi
    case "$out" in
        *KC_ISSUER*) ;;
        *) fail "$f must name KC_ISSUER in the refusal, got: $out" ;;
    esac
    # Both build protocol endpoints from the whole issuer, so both must
    # refuse a value that names no realm.
    if out="$(run_bounded env KC_ISSUER=https://auth.example.com node "$f" 2>&1)"; then
        fail "$f must refuse an issuer that names no realm"
    fi
    case "$out" in
        *"must name a realm"*) ;;
        *) fail "$f must name the realm rule, got: $out" ;;
    esac
    # A trailing slash leaves the realm segment unterminated.
    if out="$(run_bounded env KC_ISSUER=https://x/realms/talos-cloud/ node "$f" 2>&1)"; then
        fail "$f must refuse an issuer ending at a slash"
    fi
    case "$out" in
        *"must not end at a slash"*) ;;
        *) fail "$f must refuse a trailing slash by name, got: $out" ;;
    esac
    # A query or fragment would be appended into every endpoint.
    if out="$(run_bounded env KC_ISSUER='https://x/realms/talos-cloud?x=1' node "$f" 2>&1)"; then
        fail "$f must refuse an issuer carrying a query"
    fi
    case "$out" in
        *"query or fragment"*) ;;
        *) fail "$f must refuse a query by name, got: $out" ;;
    esac
    # Only http(s) is a provider address.
    if out="$(run_bounded env KC_ISSUER='ftp://x/realms/talos-cloud' node "$f" 2>&1)"; then
        fail "$f must refuse a non-http(s) issuer"
    fi
    case "$out" in
        *"http(s)"*) ;;
        *) fail "$f must refuse the scheme by name, got: $out" ;;
    esac
    # A value the URL parser normalizes maps to another path.
    if out="$(run_bounded env KC_ISSUER='https://x/a/../realms/talos-cloud' node "$f" 2>&1)"; then
        fail "$f must refuse an issuer that needs normalization"
    fi
    case "$out" in
        *"normalization"*) ;;
        *) fail "$f must refuse normalization by name, got: $out" ;;
    esac
done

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
const pathFile = process.argv[3];
const actionFile = process.argv[4];
const failFile = process.argv[5];
const passwordFile = process.argv[6];
const overlapFile = process.argv[7];
const issueFile = process.argv[8];
const nameFile = process.argv[9];
const emailFile = process.argv[10];
const actions = new Map();
let raced = false;
let checking = false;
let verifiedSessions = 0;
let staleTokenSimulated = false;
http
  .createServer(async (req, res) => {
    if (req.url.endsWith('/protocol/openid-connect/token')) {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      const grant = new URLSearchParams(Buffer.concat(chunks).toString('utf8'));
      if (grant.get('grant_type') === 'password') {
        if (grant.get('password') === 'half-set-up') {
          res.writeHead(400, { 'content-type': 'application/json' });
          res.end(
            JSON.stringify({ error: 'invalid_grant', error_description: 'Account is not fully set up' }),
          );
          return;
        }
        if (grant.get('password') === 'client-misconfigured') {
          res.writeHead(401, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ error: 'invalid_client' }));
          return;
        }
        const valid =
          grant.get('client_id') === 'sites-sessions' &&
          grant.get('client_secret') === 'secret' &&
          grant.get('username') === 'user1@talos-cloud.local' &&
          grant.get('password') === 'current-secret';
        if (!valid) {
          res.writeHead(401, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ error: 'invalid_grant' }));
          return;
        }
        if (checking) fs.writeFileSync(overlapFile, 'two checks at once\n');
        checking = true;
        await new Promise((resolve) => setTimeout(resolve, 150));
        checking = false;
        verifiedSessions += 1;
        const sessionState = `verify-${verifiedSessions}`;
        fs.appendFileSync(issueFile, `${sessionState}\n`);
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(
          JSON.stringify({
            access_token: 'user-token',
            expires_in: 60,
            session_state: sessionState,
          }),
        );
        return;
      }
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ access_token: 'admin-token', expires_in: 60 }));
      return;
    }
    if (req.headers.authorization !== 'Bearer admin-token') {
      res.writeHead(401).end();
      return;
    }
    if (req.method === 'DELETE' && /^(?:\/keycloak)?\/admin\/realms\/talos-cloud\/sessions\//.test(req.url)) {
      const ending = req.url.split('/').pop();
      // One verification session answers 401 first, modelling a stale cached
      // admin token; the retry must still end it.
      if (ending.startsWith('verify-') && !staleTokenSimulated) {
        staleTokenSimulated = true;
        res.writeHead(401, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ error: 'invalid_token' }));
        return;
      }
      fs.appendFileSync(file, `${ending}\n`);
      fs.appendFileSync(pathFile, `${req.url}\n`);
      res.writeHead(204).end();
      return;
    }
    const user = /(?:^|\/)admin\/realms\/talos-cloud\/users\/([^/]+)$/.exec(req.url);
    if (user && req.method === 'GET') {
      const queued =
        actions.get(user[1]) ||
        (user[1] === 'abc-123'
          ? ['UPDATE_PASSWORD']
          : user[1] === 'prearmed' || user[1] === 'pending'
            ? ['CONFIGURE_TOTP']
            : []);
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(
        JSON.stringify({
          requiredActions: queued,
          username: 'user1@talos-cloud.local',
          email: 'current@example.com',
        }),
      );
      return;
    }
    const reset = /(?:^|\/)admin\/realms\/talos-cloud\/users\/([^/]+)\/reset-password$/.exec(req.url);
    if (reset && req.method === 'PUT') {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
      if (body.value === 'server-error') {
        res.writeHead(500).end();
        return;
      }
      if (body.value === 'policy-refused') {
        res.writeHead(400, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ errorMessage: 'Password must not be equal to username' }));
        return;
      }
      fs.appendFileSync(passwordFile, `${reset[1]}:${body.value}:${body.temporary}\n`);
      res.writeHead(204).end();
      return;
    }
    if (user && req.method === 'PUT') {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      if (failFile && fs.existsSync(failFile)) {
        res.writeHead(500).end();
        return;
      }
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
      if (body.firstName !== undefined || body.lastName !== undefined) {
        fs.appendFileSync(nameFile, `${user[1]}:${body.firstName || ''}:${body.lastName || ''}\n`);
        res.writeHead(204).end();
        return;
      }
      if (body.email !== undefined) {
        fs.appendFileSync(emailFile, `${user[1]}:${body.email}\n`);
        res.writeHead(204).end();
        return;
      }
      let next = body.requiredActions || [];
      if (user[1] === 'racer' && !raced && next.includes('CONFIGURE_TOTP')) {
        raced = true;
        next = [...next.filter((action) => action !== 'CONFIGURE_TOTP'), 'VERIFY_EMAIL'];
      }
      actions.set(user[1], next);
      fs.appendFileSync(actionFile, `${user[1]}:${next.join(',')}\n`);
      res.writeHead(204).end();
      return;
    }
    const credentials = /(?:^|\/)admin\/realms\/talos-cloud\/users\/([^/]+)\/credentials$/.exec(req.url);
    if (credentials && req.method === 'GET') {
      res.writeHead(200, { 'content-type': 'application/json' });
      const otp = credentials[1] === 'abc-123' || credentials[1] === 'otp-member';
      res.end(JSON.stringify(otp ? [{ type: 'otp' }] : []));
      return;
    }
    res.writeHead(404).end();
  })
  .listen(18095, '127.0.0.1');
JS
node "$sandbox/stub.js" "$sandbox/seen" "$sandbox/seen-path" "$sandbox/actions" "$sandbox/fail-write" "$sandbox/passwords" "$sandbox/overlap" "$sandbox/verify-issued" "$sandbox/names" "$sandbox/email-log" &
stub_pid=$!

KC_ISSUER="http://127.0.0.1:18095/realms/talos-cloud" \
    KC_SESSIONS_CLIENT_ID=sites-sessions KC_SESSIONS_CLIENT_SECRET=secret \
    SESSIONS_STATE_DIR="$sandbox/state" SESSIONS_SWEEP_MS=100 \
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

arm() {
    curl -s -o /dev/null -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer let-me-in' -H 'content-type: application/json' \
        --data "{\"flow\":\"$2\",\"expiresAt\":${3:-9999999999}}" \
        "http://127.0.0.1:18096/accounts/$1/second-factor"
}
clear() {
    curl -s -o /dev/null -w '%{http_code}' -X DELETE \
        -H 'Authorization: Bearer let-me-in' \
        "http://127.0.0.1:18096/accounts/$1/second-factor?flow=$2"
}

code="$(arm abc-123 flow-alpha)"
[ "$code" = "204" ] || fail "arming the second factor must answer 204, got ${code}"
grep -qx 'abc-123:UPDATE_PASSWORD,CONFIGURE_TOTP' "$sandbox/actions" ||
    fail "arming must merge the action the provider already queued"
before="$(wc -l <"$sandbox/actions" | tr -d ' ')"
code="$(arm abc-123 flow-alpha)"
[ "$code" = "204" ] || fail "replaying an arm must answer 204, got ${code}"
after="$(wc -l <"$sandbox/actions" | tr -d ' ')"
[ "$before" = "$after" ] || fail "replaying an arm must not rewrite the provider"
code="$(arm abc-123 flow-beta)"
[ "$code" = "204" ] || fail "a concurrent arm must answer 204, got ${code}"
after="$(wc -l <"$sandbox/actions" | tr -d ' ')"
[ "$before" = "$after" ] || fail "a concurrent arm must not rewrite the provider"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
[ "$body" = '{"configured":true,"armed":true}' ] ||
    fail "the state must report the credential and armed action, got ${body}"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor?flow=flow-alpha")"
[ "$body" = '{"active":true}' ] || fail "an armed flow must be active, got ${body}"
code="$(clear abc-123 flow-alpha)"
[ "$code" = "204" ] || fail "clearing one flow must answer 204, got ${code}"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor?flow=flow-alpha")"
[ "$body" = '{"active":false}' ] || fail "a cleared flow must be inactive, got ${body}"
after="$(wc -l <"$sandbox/actions" | tr -d ' ')"
[ "$before" = "$after" ] || fail "clearing one concurrent flow must keep the action"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
[ "$body" = '{"configured":true,"armed":true}' ] ||
    fail "the other flow must keep the action armed, got ${body}"
code="$(clear abc-123 flow-alpha)"
[ "$code" = "204" ] || fail "replaying a cancel must answer 204, got ${code}"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
[ "$body" = '{"configured":true,"armed":true}' ] ||
    fail "a replayed cancel must not touch another flow, got ${body}"
code="$(clear abc-123 flow-beta)"
[ "$code" = "204" ] || fail "clearing the last flow must answer 204, got ${code}"
[ "$(tail -n1 "$sandbox/actions")" = 'abc-123:UPDATE_PASSWORD' ] ||
    fail "clearing must remove only the TOTP action"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
[ "$body" = '{"configured":true,"armed":false}' ] ||
    fail "the cleared state must report disarmed, got ${body}"

# A completed flow removes the action and invalidates every other hold.
code="$(arm abc-123 flow-done)"
[ "$code" = "204" ] || fail "arming the completing flow must answer 204, got ${code}"
code="$(arm abc-123 flow-left)"
[ "$code" = "204" ] || fail "arming the leftover flow must answer 204, got ${code}"
code="$(curl -s -o /dev/null -w '%{http_code}' -X DELETE \
    -H 'Authorization: Bearer let-me-in' \
    "http://127.0.0.1:18096/accounts/abc-123/second-factor?flow=flow-done&complete=1")"
[ "$code" = "204" ] || fail "completing a flow must answer 204, got ${code}"
[ "$(tail -n1 "$sandbox/actions")" = 'abc-123:UPDATE_PASSWORD' ] ||
    fail "completing must remove the TOTP action"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor?flow=flow-left")"
[ "$body" = '{"active":false}' ] || fail "a leftover flow must be invalidated, got ${body}"
code="$(curl -s -o /dev/null -w '%{http_code}' -X DELETE \
    -H 'Authorization: Bearer let-me-in' \
    "http://127.0.0.1:18096/accounts/abc-123/second-factor?flow=flow-done&complete=1")"
[ "$code" = "409" ] || fail "completing a consumed flow must answer 409, got ${code}"

# An expired flow is swept and the action it held is removed.
code="$(arm abc-123 flow-past 1)"
[ "$code" = "204" ] || fail "arming an expired flow must answer 204, got ${code}"
for _ in $(seq 1 30); do
    body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
    case "$body" in *'"armed":false'*) break ;; esac
    sleep 0.1
done
[ "$body" = '{"configured":true,"armed":false}' ] ||
    fail "the sweep must remove an expired flow's action, got ${body}"

code="$(arm prearmed flow-pre)"
[ "$code" = "204" ] || fail "arming a pre-queued account must answer 204, got ${code}"
code="$(clear prearmed flow-pre)"
[ "$code" = "204" ] || fail "clearing a pre-queued account must answer 204, got ${code}"
if grep -Fq 'prearmed:' "$sandbox/actions"; then
    fail "a pre-existing required action must be preserved, not rewritten"
fi
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/other/second-factor")"
[ "$body" = '{"configured":false,"armed":false}' ] ||
    fail "an account without TOTP must report no credential, got ${body}"

# A concurrent writer that replaces the list mid-flow is detected and re-merged.
code="$(arm racer flow-race)"
[ "$code" = "204" ] || fail "arming across a concurrent write must answer 204, got ${code}"
[ "$(tail -n1 "$sandbox/actions")" = 'racer:VERIFY_EMAIL,CONFIGURE_TOTP' ] ||
    fail "arming must re-apply its action on top of the concurrent list, got $(tail -n1 "$sandbox/actions")"

# A failed final cleanup keeps its hold, so the retry can remove the action.
code="$(arm abc-123 flow-fail)"
[ "$code" = "204" ] || fail "re-arming before cleanup retry must answer 204, got ${code}"
: >"$sandbox/fail-write"
code="$(clear abc-123 flow-fail)"
[ "$code" = "502" ] || fail "a failed cleanup write must answer 502, got ${code}"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
[ "$body" = '{"configured":true,"armed":true}' ] ||
    fail "a failed cleanup write must leave the action armed, got ${body}"
rm -f "$sandbox/fail-write"
code="$(clear abc-123 flow-fail)"
[ "$code" = "204" ] || fail "the cleanup retry must answer 204, got ${code}"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
[ "$body" = '{"configured":true,"armed":false}' ] ||
    fail "the retried cleanup must remove the action, got ${body}"

echo "      - reading and writing the recovery address through the provider"
: >"$sandbox/email-log"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/member/email")"
[ "$body" = '{"email":"current@example.com"}' ] ||
    fail "the service must return the provider's current recovery address, got ${body}"
code="$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    -H 'Authorization: Bearer let-me-in' -H 'content-type: application/json' \
    --data '{"email":"new@example.com"}' \
    "http://127.0.0.1:18096/accounts/member/email")"
[ "$code" = "204" ] || fail "a recovery-address write must answer 204, got ${code}"
grep -qx 'member:new@example.com' "$sandbox/email-log" ||
    fail "the recovery-address write must reach the provider, got $(cat "$sandbox/email-log")"
code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer wrong' \
    "http://127.0.0.1:18096/accounts/member/email")"
[ "$code" = "401" ] || fail "a wrong bearer must not read a recovery address, got ${code}"

echo "      - changing a name writes the member's names to the provider"
change_name() {
    curl -s -o "$sandbox/name-body" -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer let-me-in' -H 'content-type: application/json' \
        --data "{\"firstName\":\"$2\",\"lastName\":\"$3\"}" \
        "http://127.0.0.1:18096/accounts/$1/name"
}
: >"$sandbox/names"
code="$(change_name member Ada Lovelace)"
[ "$code" = "204" ] || fail "a valid name change must answer 204, got ${code}: $(cat "$sandbox/name-body")"
grep -qx 'member:Ada:Lovelace' "$sandbox/names" ||
    fail "the name change must PUT firstName and lastName to the provider, got $(cat "$sandbox/names")"
code="$(change_name member Ada '')"
[ "$code" = "204" ] || fail "a member with one name must answer 204, got ${code}: $(cat "$sandbox/name-body")"
grep -qx 'member:Ada:$' "$sandbox/names" ||
    fail "an empty surname must be sent as an empty string, got $(cat "$sandbox/names")"
code="$(change_name member '' Lovelace)"
[ "$code" = "400" ] || fail "a missing first name must answer 400, got ${code}"
code="$(change_name member "$(printf 'a%.0s' $(seq 1 81))" Lovelace)"
[ "$code" = "400" ] || fail "a first name over 80 characters must answer 400, got ${code}"
code="$(change_name member Ada "$(printf 'a%.0s' $(seq 1 81))")"
[ "$code" = "400" ] || fail "a surname over 80 characters must answer 400, got ${code}"
[ "$(wc -l <"$sandbox/names" | tr -d ' ')" = "2" ] ||
    fail "a refused name change must not reach the provider, got $(cat "$sandbox/names")"
: >"$sandbox/fail-write"
code="$(change_name member Ada Lovelace)"
rm -f "$sandbox/fail-write"
[ "$code" = "502" ] || fail "a provider failure on a name change must answer 502, got ${code}"
code="$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    -H 'Authorization: Bearer wrong' -H 'content-type: application/json' \
    --data '{"firstName":"Ada","lastName":"Lovelace"}' \
    "http://127.0.0.1:18096/accounts/member/name")"
[ "$code" = "401" ] || fail "a wrong bearer must not change a name, got ${code}"

echo "      - changing a password needs the current one and the provider's consent"
change_password() {
    curl -s -o "$sandbox/pw-body" -w '%{http_code}' -X POST \
        -H 'Authorization: Bearer let-me-in' -H 'content-type: application/json' \
        --data "{\"current\":\"$2\",\"password\":\"$3\"}" \
        "http://127.0.0.1:18096/accounts/$1/password"
}
: >"$sandbox/passwords"
code="$(change_password member wrong-secret new-secret-pass)"
[ "$code" = "403" ] || fail "a wrong current password must answer 403, got ${code}"
[ ! -s "$sandbox/passwords" ] || fail "a wrong current password must not write a new one"
code="$(change_password member client-misconfigured new-secret-pass)"
[ "$code" = "502" ] || fail "an invalid client must answer 502, not wrong password, got ${code}"
# Two changes for one account run one at a time: the second cannot validate the
# old password while the first holds the account.
: >"$sandbox/overlap"
change_password member current-secret concurrent-one >"$sandbox/pw1-code" &
pw1=$!
change_password member current-secret concurrent-two >"$sandbox/pw2-code" &
pw2=$!
wait "$pw1" "$pw2"
[ ! -s "$sandbox/overlap" ] || fail "two password changes for one account must not overlap"
[ "$(cat "$sandbox/pw1-code")" = "204" ] && [ "$(cat "$sandbox/pw2-code")" = "204" ] ||
    fail "both serialized changes must answer 204, got $(cat "$sandbox/pw1-code")/$(cat "$sandbox/pw2-code")"
code="$(change_password member current-secret new-secret-pass)"
[ "$code" = "204" ] || fail "the right current password must answer 204, got ${code}"
grep -qx 'member:new-secret-pass:false' "$sandbox/passwords" ||
    fail "the new password must be written as a permanent credential, got $(cat "$sandbox/passwords")"
# A member with TOTP enrolled must still be able to prove the password: the
# direct-grant OTP step is disabled for this grant (bootstrap.sh).
code="$(change_password otp-member current-secret new-secret-pass)"
[ "$code" = "204" ] || fail "a TOTP-enrolled member must answer 204, got ${code}"
# A pending required action (an armed second-factor setup, a temporary reset)
# makes the provider refuse the grant; that is not a wrong password.
code="$(change_password pending current-secret new-secret-pass)"
[ "$code" = "409" ] || fail "a pending required action must answer 409, got ${code}"
grep -Fq 'pending-action' "$sandbox/pw-body" ||
    fail "a pending action must be named, got $(cat "$sandbox/pw-body")"
code="$(change_password member half-set-up new-secret-pass)"
[ "$code" = "409" ] || fail "a grant refused for a pending action must answer 409, got ${code}"
code="$(change_password member current-secret policy-refused)"
[ "$code" = "400" ] || fail "a password the provider refuses must answer 400, got ${code}"
grep -Fq 'equal to username' "$sandbox/pw-body" ||
    fail "the provider's policy reason must reach the caller, got $(cat "$sandbox/pw-body")"
# The password grant opens a provider session; none may be left behind, a
# refused write included.
[ "$(wc -l <"$sandbox/verify-issued" | tr -d ' ')" -ge 4 ] ||
    fail "the stub never issued a verification session"
[ "$(grep -c '^verify-' "$sandbox/seen")" -eq "$(wc -l <"$sandbox/verify-issued" | tr -d ' ')" ] ||
    fail "every verification session must be ended, refused write included"
code="$(change_password member current-secret server-error)"
[ "$code" = "502" ] || fail "a provider failure setting the password must answer 502, got ${code}"
[ "$(grep -c '^verify-' "$sandbox/seen")" -eq "$(wc -l <"$sandbox/verify-issued" | tr -d ' ')" ] ||
    fail "every verification session must be ended, provider failure included"
code="$(change_password member '' new-secret-pass)"
[ "$code" = "400" ] || fail "a missing current password must answer 400, got ${code}"
code="$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    -H 'Authorization: Bearer wrong' -H 'content-type: application/json' \
    --data '{"current":"current-secret","password":"new-secret-pass"}' \
    "http://127.0.0.1:18096/accounts/member/password")"
[ "$code" = "401" ] || fail "a wrong bearer must not change a password, got ${code}"

# The hold survives a service restart, so a cancelled flow still clears it.
code="$(arm abc-123 flow-restart)"
[ "$code" = "204" ] || fail "arming before restart must answer 204, got ${code}"
ls "$sandbox/state"/*.json >/dev/null 2>&1 ||
    fail "the hold must be written to the state directory"
kill "$sessions_pid" 2>/dev/null || true
unset sessions_pid
KC_ISSUER="http://127.0.0.1:18095/realms/talos-cloud" \
    KC_SESSIONS_CLIENT_ID=sites-sessions KC_SESSIONS_CLIENT_SECRET=secret \
    SESSIONS_STATE_DIR="$sandbox/state" SESSIONS_SWEEP_MS=100 \
    SESSIONS_TOKEN=let-me-in PORT=18096 node "$SESSIONS" >>"$sandbox/sessions.log" 2>&1 &
sessions_pid=$!
for _ in $(seq 1 40); do
    curl -sf "http://127.0.0.1:18096/healthz" >/dev/null 2>&1 && break
    sleep 0.25
done
code="$(clear abc-123 flow-restart)"
[ "$code" = "204" ] || fail "a restarted service must clear the saved hold, got ${code}"
body="$(curl -s -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18096/accounts/abc-123/second-factor")"
[ "$body" = '{"configured":true,"armed":false}' ] ||
    fail "the restarted service must remove the action, got ${body}"

# A path-prefixed issuer must keep its prefix on the admin and token URLs, the
# way the shell consumers preserve everything before /realms/.
kill "$sessions_pid" 2>/dev/null || true
unset sessions_pid
KC_ISSUER="http://127.0.0.1:18095/keycloak/realms/talos-cloud" \
    KC_SESSIONS_CLIENT_ID=sites-sessions KC_SESSIONS_CLIENT_SECRET=secret \
    SESSIONS_STATE_DIR="$sandbox/state" SESSIONS_SWEEP_MS=100 \
    SESSIONS_TOKEN=let-me-in PORT=18097 node "$SESSIONS" >>"$sandbox/sessions.log" 2>&1 &
sessions_pid=$!
for _ in $(seq 1 40); do
    curl -sf "http://127.0.0.1:18097/healthz" >/dev/null 2>&1 && break
    sleep 0.25
done
curl -sf "http://127.0.0.1:18097/healthz" >/dev/null 2>&1 ||
    fail "the prefixed service never answered: $(cat "$sandbox/sessions.log")"
code="$(curl -s -o /dev/null -w '%{http_code}' -X DELETE \
    -H 'Authorization: Bearer let-me-in' "http://127.0.0.1:18097/sessions/abc-123")"
[ "$code" = "204" ] || fail "a prefixed issuer must still end a session, got ${code}"
grep -qx '/keycloak/admin/realms/talos-cloud/sessions/abc-123' "$sandbox/seen-path" ||
    fail "the admin URL dropped the issuer's path prefix"

echo "    session service contract is valid"
