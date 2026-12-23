// Ends a session at the identity provider, on behalf of the portal, and writes
// the account attributes the portal owns: the recovery address, the password,
// and the second factor's required action.
//
// The portal must do all of this without holding a provider credential itself,
// so it holds one narrow credential instead: this service, and nothing else in
// the cluster, can delete a realm session, set a recovery address or password,
// or arm and clear the second-factor action. It runs no user code and serves
// nothing public.
const crypto = require('node:crypto');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const http = require('node:http');
const path = require('node:path');

const PORT = Number(process.env.PORT || 8090);
const STATE_DIR = process.env.SESSIONS_STATE_DIR || '/tmp/sites-sessions-state';
fs.mkdirSync(STATE_DIR, { recursive: true });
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
const holds = new Map();
const userLocks = new Map();
const MAX_FLOWS = 8;

function holdsPath(userId) {
  const name = crypto.createHash('sha256').update(userId).digest('hex');
  return path.join(STATE_DIR, `${name}.json`);
}

function loadHold(userId) {
  if (holds.has(userId)) return holds.get(userId);
  try {
    const data = JSON.parse(fs.readFileSync(holdsPath(userId), 'utf8'));
    if (
      data &&
      data.subject === userId &&
      typeof data.preexisting === 'boolean' &&
      data.flows &&
      typeof data.flows === 'object'
    ) {
      const flows = new Map();
      for (const [id, expiresAt] of Object.entries(data.flows)) {
        if (typeof expiresAt === 'number' && Number.isFinite(expiresAt)) flows.set(id, expiresAt);
      }
      const hold = { preexisting: data.preexisting, flows };
      holds.set(userId, hold);
      return hold;
    }
  } catch {
    // No saved hold for this subject.
  }
  return null;
}

async function saveHold(userId, hold) {
  if (!hold || hold.flows.size === 0) {
    await fsp.rm(holdsPath(userId), { force: true });
    holds.delete(userId);
    return;
  }
  const file = holdsPath(userId);
  const temp = `${file}.${process.pid}.tmp`;
  const data = {
    subject: userId,
    preexisting: hold.preexisting,
    flows: Object.fromEntries(hold.flows),
  };
  await fsp.writeFile(temp, JSON.stringify(data));
  await fsp.rename(temp, file);
  holds.set(userId, hold);
}

function withUserLock(userId, task) {
  const previous = userLocks.get(userId) || Promise.resolve();
  const result = previous.then(task, task);
  const settled = result.catch(() => {});
  userLocks.set(userId, settled);
  return result.finally(() => {
    if (userLocks.get(userId) === settled) userLocks.delete(userId);
  });
}

async function readRequiredActions(userId, token) {
  const response = await fetch(`${ADMIN}/users/${encodeURIComponent(userId)}`, {
    headers: { authorization: `Bearer ${token}` },
  });
  if (!response.ok) {
    console.error(`[sessions] the provider answered ${response.status} reading the account`);
    return null;
  }
  const user = await response.json().catch(() => ({}));
  return new Set(user.requiredActions || []);
}

async function writeRequiredActions(userId, token, actions) {
  const changed = await fetch(`${ADMIN}/users/${encodeURIComponent(userId)}`, {
    method: 'PUT',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({ requiredActions: [...actions] }),
  });
  if (!changed.ok) {
    console.error(`[sessions] the provider answered ${changed.status} for a second factor`);
    return false;
  }
  return true;
}

// The provider has no conditional update — PUT /users/{id} replaces the whole
// requiredActions list (Keycloak 26.8.2 UserResource.updateUser). Read right
// before writing and read back after, re-applying only our one action on top
// of whatever list is there, so a concurrent writer's list is merged, not
// dropped from our snapshot.
async function setRequiredAction(userId, token, action, wanted) {
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const actions = await readRequiredActions(userId, token);
    if (!actions) return false;
    if (actions.has(action) === wanted) return true;
    if (wanted) actions.add(action);
    else actions.delete(action);
    if (!(await writeRequiredActions(userId, token, actions))) return false;
    const confirmed = await readRequiredActions(userId, token);
    if (!confirmed) return false;
    if (confirmed.has(action) === wanted) return true;
  }
  return false;
}

async function removeRequiredAction(userId, token) {
  return setRequiredAction(userId, token, 'CONFIGURE_TOTP', false);
}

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
  const accountName = /^\/accounts\/([^/]+)\/name$/.exec(url.pathname);
  const accountPassword = /^\/accounts\/([^/]+)\/password$/.exec(url.pathname);
  const secondFactor = /^\/accounts\/([^/]+)\/second-factor$/.exec(url.pathname);
  if (!session && !account && !accountName && !accountPassword && !secondFactor) {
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
  // The provider owns the secret; this arms, reads
  // and clears only its required action.
  if (secondFactor) {
    const base = `${ADMIN}/users/${encodeURIComponent(secondFactor[1])}`;
    try {
      const token = await adminToken();
      if (req.method === 'GET') {
        const flowId = url.searchParams.get('flow');
        if (flowId) {
          const hold = loadHold(secondFactor[1]);
          send(res, 200, { active: Boolean(hold && hold.flows.has(flowId)) });
          return;
        }
        const headers = { authorization: `Bearer ${token}` };
        const [listed, current] = await Promise.all([
          fetch(`${base}/credentials`, { headers }),
          fetch(base, { headers }),
        ]);
        if (!listed.ok || !current.ok) {
          console.error(`[sessions] the provider answered ${listed.status}/${current.status}`);
          send(res, 502, { error: 'the provider refused' });
          return;
        }
        const credentials = await listed.json().catch(() => null);
        const user = await current.json().catch(() => null);
        if (!Array.isArray(credentials) || !user) {
          send(res, 502, { error: 'the provider refused' });
          return;
        }
        send(res, 200, {
          configured: credentials.some((credential) => credential.type === 'otp'),
          armed: (user.requiredActions || []).includes('CONFIGURE_TOTP'),
        });
        return;
      }
      if (req.method === 'POST' || req.method === 'DELETE') {
        const userId = secondFactor[1];
        if (req.method === 'POST') {
          let body;
          try {
            const chunks = [];
            for await (const chunk of req) chunks.push(chunk);
            body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
          } catch {
            send(res, 400, { error: 'the body is not json' });
            return;
          }
          const flowId = String((body && body.flow) || '');
          const expiresAt = Number(body && body.expiresAt);
          if (!/^[A-Za-z0-9_-]{8,128}$/.test(flowId) || !Number.isFinite(expiresAt)) {
            send(res, 400, { error: 'a flow and expiry are required' });
            return;
          }
          await withUserLock(userId, async () => {
            const actions = await readRequiredActions(userId, token);
            if (!actions) {
              send(res, 502, { error: 'the provider refused' });
              return;
            }
            const now = Date.now() / 1000;
            let hold = loadHold(userId);
            if (hold && actions.has('CONFIGURE_TOTP') && hold.flows.has(flowId)) {
              send(res, 204);
              return;
            }
            if (hold) {
              hold = {
                preexisting: hold.preexisting,
                flows: new Map([...hold.flows].filter(([, expires]) => expires > now)),
              };
            }
            let next;
            if (!actions.has('CONFIGURE_TOTP')) {
              next = { preexisting: false, flows: new Map(hold ? hold.flows : []) };
            } else if (hold) {
              next = { preexisting: hold.preexisting, flows: new Map(hold.flows) };
            } else {
              next = { preexisting: true, flows: new Map() };
            }
            if (next.flows.size >= MAX_FLOWS) {
              send(res, 429, { error: 'too many open flows' });
              return;
            }
            next.flows.set(flowId, expiresAt);
            if (!actions.has('CONFIGURE_TOTP')) {
              await saveHold(userId, next);
              if (!(await setRequiredAction(userId, token, 'CONFIGURE_TOTP', true))) {
                try {
                  await saveHold(userId, hold);
                } catch {
                  // Keep the provider error.
                }
                send(res, 502, { error: 'the provider refused' });
                return;
              }
            } else {
              await saveHold(userId, next);
            }
            console.log('[sessions] armed a second factor');
            send(res, 204);
          });
          return;
        }
        const flowId = url.searchParams.get('flow') || '';
        const complete = url.searchParams.get('complete') === '1';
        if (!/^[A-Za-z0-9_-]{8,128}$/.test(flowId)) {
          send(res, 400, { error: 'a flow is required' });
          return;
        }
        await withUserLock(userId, async () => {
          const hold = loadHold(userId);
          if (!hold || !hold.flows.has(flowId)) {
            if (complete) {
              send(res, 409, { error: 'that flow is not active' });
              return;
            }
            send(res, 204);
            return;
          }
          if (complete) {
            if (!hold.preexisting && !(await removeRequiredAction(userId, token))) {
              send(res, 502, { error: 'the provider refused' });
              return;
            }
            await saveHold(userId, null);
            console.log('[sessions] completed a second factor');
            send(res, 204);
            return;
          }
          const next = { preexisting: hold.preexisting, flows: new Map(hold.flows) };
          next.flows.delete(flowId);
          if (next.flows.size > 0) {
            await saveHold(userId, next);
            send(res, 204);
            return;
          }
          if (hold.preexisting) {
            await saveHold(userId, null);
            send(res, 204);
            return;
          }
          if (!(await removeRequiredAction(userId, token))) {
            send(res, 502, { error: 'the provider refused' });
            return;
          }
          await saveHold(userId, null);
          console.log('[sessions] cleared a second factor');
          send(res, 204);
        });
        return;
      }
      send(res, 405, { error: 'use GET, POST or DELETE' });
    } catch (error) {
      console.error(`[sessions] ${error.message}`);
      send(res, 502, { error: 'the provider is unreachable' });
    }
    return;
  }

  // ── the member's name ──────────────────────────────────────────────────────
  if (accountName) {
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
    const firstName = String((body && body.firstName) || '').trim();
    const lastName = String((body && body.lastName) || '').trim();
    if (!firstName || firstName.length > 80 || lastName.length > 80) {
      send(res, 400, {
        error: 'a first name is required and both names may be at most 80 characters',
      });
      return;
    }
    try {
      const token = await adminToken();
      const changed = await fetch(`${ADMIN}/users/${encodeURIComponent(accountName[1])}`, {
        method: 'PUT',
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        body: JSON.stringify({ firstName, lastName }),
      });
      if (!changed.ok) {
        console.error(`[sessions] the provider answered ${changed.status} for a name change`);
        send(res, 502, { error: 'the provider refused' });
        return;
      }
      console.log('[sessions] changed a member name');
      send(res, 204);
    } catch (error) {
      console.error(`[sessions] ${error.message}`);
      send(res, 502, { error: 'the provider is unreachable' });
    }
    return;
  }

  // ── the recovery address ───────────────────────────────────────────────────
  // One attribute, on the account the portal already knows: the address Talos Cloud
  // issued is the username and is never written here.
  if (account) {
    if (req.method === 'GET') {
      try {
        const token = await adminToken();
        const current = await fetch(`${ADMIN}/users/${encodeURIComponent(account[1])}`, {
          headers: { authorization: `Bearer ${token}` },
        });
        if (!current.ok) {
          console.error(
            `[sessions] the provider answered ${current.status} reading the recovery address`,
          );
          send(res, 502, { error: 'the provider refused' });
          return;
        }
        const user = await current.json().catch(() => null);
        if (!user) {
          send(res, 502, { error: 'the provider refused' });
          return;
        }
        send(res, 200, { email: typeof user.email === 'string' ? user.email : '' });
      } catch (error) {
        console.error(`[sessions] ${error.message}`);
        send(res, 502, { error: 'the provider is unreachable' });
      }
      return;
    }
    if (req.method !== 'POST') {
      send(res, 405, { error: 'use GET or POST' });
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
    await withUserLock(account[1], async () => {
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
    });
    return;
  }

  // ── the account password ───────────────────────────────────────────────────
  // Two provider calls: a password grant proves the current one, the admin API
  // writes the new one. The provider's own policy still has the last word.
  if (accountPassword) {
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
    const current = String((body && body.current) || '');
    const password = String((body && body.password) || '');
    if (!current || !password) {
      send(res, 400, { error: 'the current and new passwords are required' });
      return;
    }
    const userId = accountPassword[1];
    try {
      // Check and write are one step for the account: two concurrent changes
      // must not both validate the old password and race the new one.
      await withUserLock(userId, async () => {
        const token = await adminToken();
        const lookup = await fetch(`${ADMIN}/users/${encodeURIComponent(userId)}`, {
          headers: { authorization: `Bearer ${token}` },
        });
        const user = await lookup.json().catch(() => null);
        if (!lookup.ok || !user || !user.username) {
          console.error(`[sessions] the provider answered ${lookup.status} reading the account`);
          send(res, 502, { error: 'the provider refused' });
          return;
        }
        // A pending required action (an armed second-factor setup, a temporary
        // reset) makes the provider refuse the password grant outright, so the
        // caller must not be told the password was wrong.
        if (Array.isArray(user.requiredActions) && user.requiredActions.length > 0) {
          send(res, 409, { error: 'pending-action' });
          return;
        }
        const verified = await fetch(`${AUTH_BASE}/realms/${REALM}/protocol/openid-connect/token`, {
          method: 'POST',
          headers: { 'content-type': 'application/x-www-form-urlencoded' },
          body: new URLSearchParams({
            grant_type: 'password',
            client_id: CLIENT_ID,
            client_secret: CLIENT_SECRET,
            username: user.username,
            password: current,
          }),
        });
        if (!verified.ok) {
          const failure = await verified.json().catch(() => ({}));
          const detail = String((failure && failure.error_description) || '');
          if (detail.includes('not fully set up')) {
            send(res, 409, { error: 'pending-action' });
            return;
          }
          if (failure.error === 'invalid_grant') {
            send(res, 403, { error: 'wrong-password' });
            return;
          }
          console.error(`[sessions] the provider answered ${verified.status} checking a password`);
          send(res, 502, { error: 'the provider refused' });
          return;
        }
        // The grant signs the member in at the provider; the session it opens is
        // never used and would linger, so it ends with the check, whatever the
        // write does.
        const grant = await verified.json().catch(() => ({}));
        const verifySession = String((grant && grant.session_state) || '');
        let status = 502;
        let payload = { error: 'the provider refused' };
        try {
          const written = await fetch(
            `${ADMIN}/users/${encodeURIComponent(userId)}/reset-password`,
            {
              method: 'PUT',
              headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
              body: JSON.stringify({ type: 'password', value: password, temporary: false }),
            },
          );
          if (written.ok) {
            console.log('[sessions] changed an account password');
            status = 204;
            payload = undefined;
          } else {
            const refusal = await written.json().catch(() => ({}));
            const detail = String(
              (refusal && (refusal.error_description || refusal.errorMessage)) || '',
            );
            if (written.status === 400) {
              console.error(`[sessions] the provider refused a password: ${detail || 'policy'}`);
              status = 400;
              payload = { error: 'policy', detail: detail || 'That password is not allowed.' };
            } else {
              console.error(
                `[sessions] the provider answered ${written.status} setting a password`,
              );
            }
          }
        } finally {
          if (verifySession) {
            try {
              // A cached admin token can expire between the write and this call;
              // a 401 drops it and asks once more, like the sign-out does.
              let ended = null;
              for (let attempt = 0; attempt < 2; attempt += 1) {
                const fresh = await adminToken();
                ended = await fetch(`${ADMIN}/sessions/${encodeURIComponent(verifySession)}`, {
                  method: 'DELETE',
                  headers: { authorization: `Bearer ${fresh}` },
                });
                if (ended.status !== 401 || attempt === 1) break;
                cached = { value: '', expires: 0 };
              }
              if (!ended || (!ended.ok && ended.status !== 404)) {
                console.error('[sessions] could not end the verification session');
              }
            } catch {
              console.error('[sessions] could not end the verification session');
            }
          }
        }
        send(res, status, payload);
      });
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

const SWEEP_MS = Number(process.env.SESSIONS_SWEEP_MS || 60_000);

async function sweep() {
  let names = [];
  try {
    names = await fsp.readdir(STATE_DIR);
  } catch {
    return;
  }
  for (const name of names) {
    if (!name.endsWith('.json')) continue;
    let data;
    try {
      data = JSON.parse(fs.readFileSync(path.join(STATE_DIR, name), 'utf8'));
    } catch {
      continue;
    }
    const userId = data && data.subject;
    if (!userId) continue;
    await withUserLock(userId, async () => {
      const hold = loadHold(userId);
      if (!hold) return;
      const now = Date.now() / 1000;
      const flows = new Map([...hold.flows].filter(([, expiresAt]) => expiresAt > now));
      if (flows.size === hold.flows.size) return;
      if (flows.size > 0) {
        await saveHold(userId, { preexisting: hold.preexisting, flows });
        return;
      }
      if (hold.preexisting) {
        await saveHold(userId, null);
        return;
      }
      const token = await adminToken();
      if (!(await removeRequiredAction(userId, token))) return;
      await saveHold(userId, null);
    }).catch((error) => console.error(`[sessions] sweep: ${error.message}`));
  }
}

setInterval(() => {
  sweep().catch(() => {});
}, SWEEP_MS).unref();
