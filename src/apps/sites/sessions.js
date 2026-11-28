// Ends a session at the identity provider, on behalf of the portal.
//
// The portal must do this without the browser, so it holds one narrow credential:
// this service, and nothing else in the cluster, can delete a realm session. It
// runs no user code and serves nothing public.
const crypto = require('node:crypto');
const http = require('node:http');

const PORT = Number(process.env.PORT || 8090);
const ISSUER = process.env.KC_ISSUER || 'https://auth.kosmos.local/realms/kosmos';
const CLIENT_ID = process.env.KC_SESSIONS_CLIENT_ID || '';
const CLIENT_SECRET = process.env.KC_SESSIONS_CLIENT_SECRET || '';
const TOKEN = process.env.SESSIONS_TOKEN || '';

const issuer = new URL(ISSUER);
const ADMIN = `${issuer.origin}/admin/realms/${issuer.pathname.split('/').filter(Boolean).pop()}`;

let cached = { value: '', expires: 0 };

async function adminToken() {
  if (cached.value && cached.expires > Date.now() + 5_000) return cached.value;
  const response = await fetch(`${issuer.origin}/realms/${issuer.pathname.split('/').filter(Boolean).pop()}/protocol/openid-connect/token`, {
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
  if (!session) {
    send(res, 404, { error: 'not found' });
    return;
  }

  const offered = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  if (!TOKEN || offered.length !== TOKEN.length ||
      !crypto.timingSafeEqual(Buffer.from(offered), Buffer.from(TOKEN))) {
    send(res, 401, { error: 'not allowed' });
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
