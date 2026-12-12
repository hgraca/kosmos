// Ends a session at the identity provider, on behalf of the portal, and writes
// the one account attribute the portal owns.
//
// The portal must do both without holding a provider credential itself, so it
// holds one narrow credential instead: this service, and nothing else in the
// cluster, can delete a realm session or set a person's recovery address. It runs
// no user code and serves nothing public.
const crypto = require('node:crypto');
const http = require('node:http');

const PORT = Number(process.env.PORT || 8090);
// Supplied by the manifest, never defaulted: this service deletes sessions at
// whatever issuer it is given, so a guessed one is a guessed realm.
const ISSUER = process.env.KC_ISSUER;
if (!ISSUER) throw new Error('KC_ISSUER must be set to the realm issuer');
const CLIENT_ID = process.env.KC_SESSIONS_CLIENT_ID || '';
const CLIENT_SECRET = process.env.KC_SESSIONS_CLIENT_SECRET || '';
const TOKEN = process.env.SESSIONS_TOKEN || '';

let issuer;
try {
  issuer = new URL(ISSUER);
} catch {
  throw new Error(`KC_ISSUER is not a URL: ${ISSUER}`);
}
if (!/^https?:$/.test(issuer.protocol)) {
  throw new Error(`KC_ISSUER must be an http(s) URL: ${ISSUER}`);
}
// Endpoints are built from the parsed path: a query or
// fragment would otherwise land inside every derived URL.
if (issuer.search || issuer.hash) {
  throw new Error(`KC_ISSUER must not carry a query or fragment: ${ISSUER}`);
}
// The realm is the issuer's last segment under /realms/, the same rule the
// scripts hold: a value without one would administer a realm named undefined.
const segments = issuer.pathname.split('/').filter(Boolean);
const REALM = segments[segments.length - 2] === 'realms' ? segments[segments.length - 1] : '';
if (!REALM) throw new Error(`KC_ISSUER must name a realm: ${ISSUER}`);
if (issuer.pathname.endsWith('/')) {
  throw new Error(`KC_ISSUER must not end at a slash: ${ISSUER}`);
}
// A value the parser had to normalize maps to another path.
if (issuer.href !== ISSUER) {
  throw new Error(`KC_ISSUER must not need normalization: ${ISSUER}`);
}
// Everything before /realms/<realm>, so a path-prefixed issuer keeps its prefix.
const AUTH_BASE = `${issuer.origin}${issuer.pathname.slice(0, -`/realms/${REALM}`.length)}`;
const ADMIN = `${AUTH_BASE}/admin/realms/${REALM}`;

let cached = { value: '', expires: 0 };

async function adminToken() {
  if (cached.value && cached.expires > Date.now() + 5_000) return cached.value;
  const response = await fetch(`${AUTH_BASE}/realms/${REALM}/protocol/openid-connect/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'client_credentials',
      client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET,
      scope: 'roles',
    }),
  });
  const body = await response.json().catch(() => ({}));
  if (!response.ok || !body.access_token) {
    throw new Error(`no admin token (${response.status})`);
  }
  cached = {
    value: body.access_token,
    expires: Date.now() + Number(body.expires_in || 60) * 1000,
  };
  return cached.value;
}

function send(res, status, body) {
  res.writeHead(status, body ? { 'content-type': 'application/json' } : {});
  res.end(body ? JSON.stringify(body) : undefined);
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');

  if (url.pathname === '/healthz') {
    res.writeHead(200, { 'content-type': 'text/plain' });
    res.end('ok');
    return;
  }

  const session = /^\/sessions\/([^/]+)$/.exec(url.pathname);
  const account = /^\/accounts\/([^/]+)\/email$/.exec(url.pathname);
  const secondFactor = /^\/accounts\/([^/]+)\/second-factor$/.exec(url.pathname);
  if (!session && !account && !secondFactor) {
    send(res, 404, { error: 'not found' });
    return;
  }

  const offered = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  if (!TOKEN || offered.length !== TOKEN.length ||
      !crypto.timingSafeEqual(Buffer.from(offered), Buffer.from(TOKEN))) {
    send(res, 401, { error: 'not allowed' });
    return;
  }

  // ── the second factor ──────────────────────────────────────────────────────
  // This arms Keycloak's own enrolment page; it never sees or stores a TOTP
  // secret. Setting an action that is already set is a no-op, so a second request
  // is harmless.
  if (secondFactor) {
    if (req.method !== 'POST') {
      send(res, 405, { error: 'use POST' });
      return;
    }
    try {
      const token = await adminToken();
      const account = `${ADMIN}/users/${encodeURIComponent(secondFactor[1])}`;
      const current = await fetch(account, { headers: { authorization: `Bearer ${token}` } });
      if (!current.ok) {
        console.error(`[sessions] the provider answered ${current.status} reading the account`);
        send(res, 502, { error: 'the provider refused' });
        return;
      }
      // A PUT carries the whole list, so replacing it would drop an action the
      // provider had already queued (`UPDATE_PASSWORD`, say). Merge instead.
      const user = await current.json().catch(() => ({}));
      const actions = new Set([...(user.requiredActions || []), 'CONFIGURE_TOTP']);
      const armed = await fetch(account, {
        method: 'PUT',
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        body: JSON.stringify({ requiredActions: [...actions] }),
      });
      if (!armed.ok) {
        console.error(`[sessions] the provider answered ${armed.status} for a second factor`);
        send(res, 502, { error: 'the provider refused' });
        return;
      }
      console.log('[sessions] armed a second factor');
      send(res, 204);
    } catch (error) {
      console.error(`[sessions] ${error.message}`);
      send(res, 502, { error: 'the provider is unreachable' });
    }
    return;
  }

  // ── the recovery address ───────────────────────────────────────────────────
  // One attribute, on the account the portal already knows: the address Kosmos
  // issued is the username and is never written here.
  if (account) {
    if (req.method !== 'POST') {
      send(res, 405, { error: 'use POST' });
      return;
    }
    let body;
    try {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
    } catch {
      send(res, 400, { error: 'the body is not json' });
      return;
    }
    const email = String((body && body.email) || '').trim();
    if (!email || email.length > 254) {
      send(res, 400, { error: 'an address is required' });
      return;
    }
    try {
      const token = await adminToken();
      const changed = await fetch(`${ADMIN}/users/${encodeURIComponent(account[1])}`, {
        method: 'PUT',
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        body: JSON.stringify({ email }),
      });
      if (!changed.ok) {
        console.error(`[sessions] the provider answered ${changed.status} for an email change`);
        send(res, 502, { error: 'the provider refused' });
        return;
      }
      console.log('[sessions] changed a recovery address');
      send(res, 204);
    } catch (error) {
      console.error(`[sessions] ${error.message}`);
      send(res, 502, { error: 'the provider is unreachable' });
    }
    return;
  }

  if (req.method !== 'DELETE') {
    send(res, 405, { error: 'use DELETE' });
    return;
  }

  try {
    // A cached admin token goes stale when the realm's scopes change under it,
    // so a 401 drops it and asks once more before giving up.
    let gone;
    for (let attempt = 0; attempt < 2; attempt += 1) {
      const token = await adminToken();
      gone = await fetch(`${ADMIN}/sessions/${encodeURIComponent(session[1])}`, {
        method: 'DELETE',
        headers: { authorization: `Bearer ${token}` },
      });
      if (gone.status !== 401 || attempt === 1) break;
      cached = { value: '', expires: 0 };
    }
    if (gone.status === 404) {
      send(res, 404, { error: 'no such session' });
      return;
    }
    if (!gone.ok) {
      console.error(`[sessions] the provider answered ${gone.status}`);
      send(res, 502, { error: 'the provider refused' });
      return;
    }
    console.log('[sessions] ended a session at the provider');
    send(res, 204);
  } catch (error) {
    console.error(`[sessions] ${error.message}`);
    send(res, 502, { error: 'the provider is unreachable' });
  }
});

server.listen(PORT, () => console.log(`[sessions] listening on ${PORT}`));
