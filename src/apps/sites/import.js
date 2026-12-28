// The cloud-import queue and provider catalogue: the portal writes one sealed
// request per member, the importer service drains it.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const TTL_MS = 7 * 24 * 60 * 60 * 1000;
const STALE_MS = 30 * 60 * 1000;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const MAX_SLUG = 58;
const REQUEST_ID = /^[0-9a-f]{16,64}$/;

// Read-only scopes only: the import proves it needs no write access.
const PROVIDERS = {
  google: {
    alias: 'google',
    label: 'Google',
    authorizeUrl: 'https://accounts.google.com/o/oauth2/v2/auth',
    tokenUrl: 'https://oauth2.googleapis.com/token',
    scope: [
      'openid',
      'email',
      'https://www.googleapis.com/auth/drive.readonly',
      'https://www.googleapis.com/auth/gmail.readonly',
      'https://www.googleapis.com/auth/calendar.readonly',
      'https://www.googleapis.com/auth/contacts.readonly',
    ].join(' '),
    authorizeParams: { access_type: 'offline', prompt: 'consent' },
  },
  microsoft: {
    alias: 'microsoft',
    label: 'Microsoft',
    authorizeUrl: 'https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize',
    tokenUrl: 'https://login.microsoftonline.com/consumers/oauth2/v2.0/token',
    scope: 'offline_access openid email User.Read Files.Read Mail.Read Calendars.Read Contacts.Read',
    authorizeParams: { response_mode: 'query' },
  },
};

// The capability the portal puts in a request and the storage service checks
// before minting, deleting or reading usage for an import key of one member: it
// binds the action to the member's namespace, that request and an expiry, and
// only the portal and storage hold the signing key — the importer only carries it.
function importCapability(capabilityKey, namespace, requestId, expiresAt) {
  const expiry = Number(expiresAt) || 0;
  const signature = crypto
    .createHmac('sha256', String(capabilityKey))
    .update(`${namespace}:${requestId}:${expiry}`)
    .digest('hex');
  return `${expiry}.${signature}`;
}

function capabilityValid(capabilityKey, namespace, requestId, capability, now = Date.now()) {
  if (!capabilityKey) return false;
  const parts = String(capability || '').split('.');
  if (parts.length !== 2) return false;
  const expiry = Number(parts[0]);
  if (!Number.isFinite(expiry) || expiry < now) return false;
  const expected = importCapability(capabilityKey, namespace, requestId, expiry);
  const offered = Buffer.from(String(capability));
  const wanted = Buffer.from(expected);
  return offered.length === wanted.length && crypto.timingSafeEqual(offered, wanted);
}

function providerOf(alias) {
  return Object.hasOwn(PROVIDERS, alias) ? PROVIDERS[alias] : null;
}

function validSlug(slug) {
  const value = String(slug || '');
  return value.length <= MAX_SLUG && SLUG.test(value);
}

// The storage namespace is the member's Keycloak user id.
function validNamespace(value) {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(String(value || ''));
}

function validRequestId(value) {
  return REQUEST_ID.test(String(value || ''));
}

// The client credentials come from the same registrations the social sign-up
// uses; a provider exists only while both its id and secret are set.
function clientsFromEnv(env = process.env) {
  const clients = {};
  for (const alias of Object.keys(PROVIDERS)) {
    const prefix = `SOCIAL_${alias.toUpperCase()}`;
    const clientId = String(env[`${prefix}_CLIENT_ID`] || '').trim();
    const clientSecret = String(env[`${prefix}_CLIENT_SECRET`] || '').trim();
    if (clientId && clientSecret) clients[alias] = { clientId, clientSecret };
  }
  return clients;
}

function loadClients(raw) {
  const parsed = typeof raw === 'string' ? safeJSON(raw) : raw;
  if (!parsed || typeof parsed !== 'object') return {};
  const clients = {};
  for (const alias of Object.keys(PROVIDERS)) {
    const entry = parsed[alias];
    if (!entry || typeof entry !== 'object') continue;
    const clientId = String(entry.clientId || '').trim();
    const clientSecret = String(entry.clientSecret || '').trim();
    if (clientId && clientSecret) clients[alias] = { clientId, clientSecret };
  }
  return clients;
}

function availableProviders(clients) {
  return Object.keys(PROVIDERS)
    .filter((alias) => clients && clients[alias])
    .map((alias) => ({ alias, label: PROVIDERS[alias].label }));
}

function authorizeUrl(alias, { redirectUri, state, clientId }) {
  const provider = providerOf(alias);
  if (!provider) return '';
  const target = new URL(provider.authorizeUrl);
  target.searchParams.set('client_id', clientId);
  target.searchParams.set('redirect_uri', redirectUri);
  target.searchParams.set('response_type', 'code');
  target.searchParams.set('scope', provider.scope);
  target.searchParams.set('state', state);
  for (const [name, value] of Object.entries(provider.authorizeParams || {})) {
    target.searchParams.set(name, value);
  }
  return target.toString();
}

async function readBody(answer) {
  try {
    return await answer.json();
  } catch {
    return {};
  }
}

function tokensFrom(answer, now = Date.now()) {
  if (!answer || typeof answer !== 'object') return { error: 'provider' };
  if (answer.error) {
    return { error: typeof answer.error === 'string' ? answer.error : 'provider' };
  }
  if (!answer.access_token) return { error: 'provider' };
  const expiresIn = Number(answer.expires_in);
  return {
    accessToken: String(answer.access_token),
    refreshToken: answer.refresh_token ? String(answer.refresh_token) : '',
    expiresAt: Number.isFinite(expiresIn) && expiresIn > 0 ? now + expiresIn * 1000 : now + 3600 * 1000,
    scope: typeof answer.scope === 'string' ? answer.scope : '',
  };
}

async function exchangeCode(alias, { clientId, clientSecret, code, redirectUri, fetchImpl = fetch, now = Date.now() }) {
  const provider = providerOf(alias);
  if (!provider || !code) return { error: 'provider' };
  const body = new URLSearchParams({
    grant_type: 'authorization_code',
    code,
    redirect_uri: redirectUri,
    client_id: clientId,
    client_secret: clientSecret,
  });
  let answer;
  try {
    answer = await fetchImpl(provider.tokenUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
      body: body.toString(),
    });
  } catch {
    return { error: 'provider' };
  }
  return tokensFrom(await readBody(answer), now);
}

async function refreshAccessToken(alias, { clientId, clientSecret, refreshToken, fetchImpl = fetch, now = Date.now() }) {
  const provider = providerOf(alias);
  if (!provider || !refreshToken) return { error: 'provider' };
  const body = new URLSearchParams({
    grant_type: 'refresh_token',
    refresh_token: refreshToken,
    client_id: clientId,
    client_secret: clientSecret,
  });
  if (alias === 'microsoft') body.set('scope', provider.scope);
  let answer;
  try {
    answer = await fetchImpl(provider.tokenUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
      body: body.toString(),
    });
  } catch {
    return { error: 'provider' };
  }
  const refreshed = tokensFrom(await readBody(answer), now);
  if (refreshed.error) return refreshed;
  // A refresh may omit the refresh token; the caller keeps the one it had.
  if (!refreshed.refreshToken) refreshed.refreshToken = refreshToken;
  return refreshed;
}

// AES-256-GCM with the SHA-256 of the shared key: the volume holds neither a
// readable token nor a ciphertext whose payload can be edited unnoticed — the
// authentication tag fails before the JSON is parsed.
function sealTokens(key, tokens) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', crypto.createHash('sha256').update(String(key)).digest(), iv);
  const data = Buffer.concat([cipher.update(JSON.stringify(tokens), 'utf8'), cipher.final()]);
  return {
    iv: iv.toString('base64'),
    data: data.toString('base64'),
    tag: cipher.getAuthTag().toString('base64'),
  };
}

function openTokens(key, sealed) {
  if (!sealed || typeof sealed !== 'object' || !sealed.iv || !sealed.data || !sealed.tag) return null;
  try {
    const decipher = crypto.createDecipheriv(
      'aes-256-gcm',
      crypto.createHash('sha256').update(String(key)).digest(),
      Buffer.from(sealed.iv, 'base64'),
    );
    decipher.setAuthTag(Buffer.from(sealed.tag, 'base64'));
    const plain = Buffer.concat([
      decipher.update(Buffer.from(sealed.data, 'base64')),
      decipher.final(),
    ]).toString('utf8');
    const tokens = JSON.parse(plain);
    if (!tokens || typeof tokens !== 'object' || typeof tokens.accessToken !== 'string') return null;
    return tokens;
  } catch {
    return null;
  }
}

function safeJSON(text) {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function readJSON(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function writeJSON(file, body) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const temp = `${file}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`;
  fs.writeFileSync(temp, JSON.stringify(body));
  fs.renameSync(temp, file);
}

function remove(...files) {
  for (const file of files) fs.rmSync(file, { force: true });
}

function requestPath(dir, slug, requestId) {
  return path.join(dir, 'requests', `${slug}.${requestId}.json`);
}

function statusPath(dir, requestId) {
  return path.join(dir, 'status', `${requestId}.json`);
}

function reportPath(dir, requestId) {
  return path.join(dir, 'reports', `${requestId}.json`);
}

function mapPath(dir, slug) {
  return path.join(dir, 'maps', `${slug}.json`);
}

function cancelPath(dir, slug) {
  return path.join(dir, 'cancelled', `${slug}.json`);
}

// The account-removal pass drops this marker before cleaning a member's import
// artifacts: a running worker checks it between steps and stops, and a queued
// request of a cancelled slug is never claimed.
function markCancelled(dir, slug, now = Date.now()) {
  if (!validSlug(slug)) return false;
  writeJSON(cancelPath(dir, slug), { slug, at: now });
  return true;
}

function clearCancelled(dir, slug) {
  if (!validSlug(slug)) return false;
  fs.rmSync(cancelPath(dir, slug), { force: true });
  return true;
}

function isCancelled(dir, slug) {
  return validSlug(slug) && fs.existsSync(cancelPath(dir, slug));
}

function requestFiles(dir, slug) {
  let names;
  try {
    names = fs.readdirSync(path.join(dir, 'requests'));
  } catch {
    return [];
  }
  const requests = [];
  for (const name of names) {
    if (!name.startsWith(`${slug}.`) || !name.endsWith('.json')) continue;
    const body = readJSON(path.join(dir, 'requests', name));
    if (!body || body.slug !== slug || !validRequestId(body.requestId)) continue;
    if (name !== `${slug}.${body.requestId}.json`) continue;
    requests.push(body);
  }
  return requests.sort(
    (a, b) => Number(b.requestedAt) - Number(a.requestedAt) || String(b.requestId).localeCompare(String(a.requestId)),
  );
}

function currentRequest(dir, slug) {
  return requestFiles(dir, slug)[0] || null;
}

function ownerMatches(request, subject) {
  return subject === undefined || request.subject === subject;
}

function readStatus(dir, requestId) {
  if (!validRequestId(requestId)) return null;
  const body = readJSON(statusPath(dir, requestId));
  if (!body || body.requestId !== requestId || typeof body.status !== 'string') return null;
  return body;
}

function readReport(dir, requestId) {
  if (!validRequestId(requestId)) return null;
  const body = readJSON(reportPath(dir, requestId));
  if (!body || body.requestId !== requestId) return null;
  return body;
}

function queue(dir, key, { slug, login, subject, provider, tokens, capabilityKey = '', now = Date.now() }) {
  if (!validSlug(slug)) return { error: 'slug' };
  if (!providerOf(provider)) return { error: 'provider' };
  if (!tokens || typeof tokens !== 'object' || typeof tokens.accessToken !== 'string') {
    return { error: 'provider' };
  }
  const current = currentRequest(dir, slug);
  if (current && ownerMatches(current, subject)) {
    const state = readStatus(dir, current.requestId);
    // The same stall window the status reports decides whether a request is
    // still live: a status-less request older than that is a stalled one a new
    // consent may replace, not one that lives out the whole request TTL.
    const fresh = now - Number(current.requestedAt) < STALE_MS;
    const live = state
      ? (state.status === 'queued' && fresh) ||
        (state.status === 'running' && now - Number(state.updatedAt || state.startedAt || 0) < STALE_MS)
      : fresh;
    if (live && now - Number(current.requestedAt) < TTL_MS) {
      return { status: state ? state.status : 'queued', requestId: current.requestId, current: true };
    }
  }
  if (current) {
    remove(
      requestPath(dir, slug, current.requestId),
      statusPath(dir, current.requestId),
      reportPath(dir, current.requestId),
    );
  }
  const requestId = crypto.randomBytes(12).toString('hex');
  writeJSON(requestPath(dir, slug, requestId), {
    slug,
    login: String(login || ''),
    subject: typeof subject === 'string' ? subject : '',
    requestId,
    provider,
    requestedAt: now,
    ...(capabilityKey ? { capability: importCapability(capabilityKey, subject, requestId, now + TTL_MS) } : {}),
    sealedTokens: sealTokens(key, tokens),
  });
  return { status: 'queued', requestId };
}

function pendingRequests(dir, now = Date.now()) {
  let names;
  try {
    names = fs.readdirSync(path.join(dir, 'requests'));
  } catch {
    return [];
  }
  const pending = [];
  for (const name of names) {
    if (!name.endsWith('.json')) continue;
    const body = readJSON(path.join(dir, 'requests', name));
    if (!body || !validSlug(body.slug) || !validRequestId(body.requestId)) continue;
    if (name !== `${body.slug}.${body.requestId}.json`) continue;
    if (!providerOf(body.provider)) continue;
    if (isCancelled(dir, body.slug)) continue;
    if (now - Number(body.requestedAt) >= TTL_MS) continue;
    const state = readStatus(dir, body.requestId);
    if (!state) {
      pending.push(body);
      continue;
    }
    if (state.status === 'queued') {
      pending.push(body);
      continue;
    }
    if (state.status === 'running') {
      const touched = Number(state.updatedAt || state.startedAt || 0);
      if (!touched || now - touched >= STALE_MS) pending.push(body);
    }
  }
  return pending.sort((a, b) => Number(a.requestedAt) - Number(b.requestedAt));
}

function lockPath(dir, requestId) {
  return path.join(dir, 'status', `${requestId}.lock`);
}

// The lock file's content is the authoritative current owner: a takeover
// replaces it before it touches the status file, so the prior owner is fenced
// the instant the new lock lands, closing the window between lock and status.
function lockOwnerOf(dir, requestId) {
  try {
    return fs.readFileSync(lockPath(dir, requestId), 'utf8');
  } catch {
    return '';
  }
}

// The lock file is the claim: a second worker that loses the exclusive create
// leaves the job to the one that won it. A lock older than the stall window can
// be taken over, and the takeover is exclusive too.
function claim(dir, request, owner, now = Date.now()) {
  if (!request || !validRequestId(request.requestId)) return null;
  const existing = readStatus(dir, request.requestId);
  if (existing && existing.status === 'completed') return null;
  if (existing && existing.status === 'running') {
    const touched = Number(existing.updatedAt || existing.startedAt || 0);
    if (touched && now - touched < STALE_MS) return null;
  }
  const lock = lockPath(dir, request.requestId);
  const take = () => {
    fs.mkdirSync(path.dirname(lock), { recursive: true });
    const handle = fs.openSync(lock, 'wx', 0o600);
    fs.writeFileSync(handle, String(owner || ''));
    fs.closeSync(handle);
    // The lock's mtime is the lease clock, not the filesystem's wall clock.
    try {
      fs.utimesSync(lock, new Date(now), new Date(now));
    } catch {
      // A filesystem that refuses the touch still leaves a fresh lock.
    }
  };
  try {
    take();
  } catch (error) {
    if (error.code !== 'EEXIST') throw error;
    let mtime = 0;
    try {
      mtime = fs.statSync(lock).mtimeMs;
    } catch {
      mtime = 0;
    }
    if (!mtime || now - mtime < STALE_MS) return null;
    fs.rmSync(lock, { force: true });
    try {
      take();
    } catch {
      return null;
    }
  }
  // Under the lock: the request must still exist on disk and the slug must not
  // have been cancelled while this worker waited — removal deletes the request
  // and clears its marker, so only reading both here closes that window.
  const onDisk = readJSON(requestPath(dir, request.slug, request.requestId));
  if (
    !onDisk ||
    onDisk.requestId !== request.requestId ||
    onDisk.slug !== request.slug ||
    isCancelled(dir, request.slug)
  ) {
    fs.rmSync(lock, { force: true });
    return null;
  }
  const next = {
    requestId: request.requestId,
    status: 'running',
    phase: 'starting',
    owner,
    startedAt: now,
    updatedAt: now,
    progress: {},
  };
  writeJSON(statusPath(dir, request.requestId), next);
  return next;
}

// Drops the sealed provider token from the request file the moment the worker
// has opened it; the request stays so the portal can still show the status.
// Erases the sealed provider token and the storage capability the moment a job
// is terminal: neither is needed again, and a removed capability cannot be
// replayed.
function discardTokens(dir, slug, requestId) {
  if (!validSlug(slug) || !validRequestId(requestId)) return false;
  const file = requestPath(dir, slug, requestId);
  const body = readJSON(file);
  if (!body || body.requestId !== requestId) return false;
  delete body.sealedTokens;
  delete body.capability;
  writeJSON(file, body);
  return true;
}

function updateStatus(dir, requestId, patch, now = Date.now(), owner = '') {
  if (!validRequestId(requestId)) return null;
  const stored = readStatus(dir, requestId);
  // Fencing: an owner-bearing call must match both the held lock and the stored
  // owner — a missing status or a taken-over lock is never this worker's.
  if (owner && (!stored || stored.owner !== owner || lockOwnerOf(dir, requestId) !== owner)) return null;
  const current = stored || { requestId, status: 'running', startedAt: now };
  const next = {
    ...current,
    ...patch,
    requestId,
    ...(owner ? { owner } : {}),
    updatedAt: now,
  };
  writeJSON(statusPath(dir, requestId), next);
  // The claim lock's mtime is the worker's heartbeat: a long job that keeps
  // updating its status keeps its lease, and removal's drain sees it active.
  try {
    const lock = lockPath(dir, requestId);
    fs.utimesSync(lock, new Date(now), new Date(now));
  } catch {
    // No lock (a completed job) or a filesystem that refuses the touch.
  }
  return next;
}

function owns(dir, requestId, owner) {
  if (!validRequestId(requestId)) return false;
  if (!owner) return true;
  const stored = readStatus(dir, requestId);
  return Boolean(stored && stored.owner === owner && lockOwnerOf(dir, requestId) === owner);
}

function finish(dir, requestId, { status, error, report, prepare }, now = Date.now(), owner = '') {
  const stored = readStatus(dir, requestId);
  // Fencing: only the stored owner holding the lock may record the terminal
  // state or release the lock.
  if (owner && (!stored || stored.owner !== owner || lockOwnerOf(dir, requestId) !== owner)) {
    return null;
  }
  const current = stored || { requestId, status: 'running', startedAt: now };
  const next = {
    ...current,
    status,
    ...(error ? { error } : {}),
    finishedAt: now,
    updatedAt: now,
  };
  delete next.error;
  if (error) next.error = error;
  // Everything that touches the request file runs before the terminal status
  // and the lock release: removal treats those as proof the worker stopped.
  if (typeof prepare === 'function') prepare();
  if (report) writeJSON(reportPath(dir, requestId), { ...report, requestId, finishedAt: now });
  writeJSON(statusPath(dir, requestId), next);
  let lockOwner = '';
  try {
    lockOwner = String(fs.readFileSync(lockPath(dir, requestId), 'utf8'));
  } catch {
    lockOwner = '';
  }
  if (!owner || lockOwner === String(owner)) {
    fs.rmSync(lockPath(dir, requestId), { force: true });
  }
  return next;
}

function status(dir, slug, now = Date.now(), subject) {
  if (!validSlug(slug)) return { status: 'none' };
  const request = currentRequest(dir, slug);
  if (!request || !ownerMatches(request, subject)) return { status: 'none' };
  if (now - Number(request.requestedAt) >= TTL_MS) return { status: 'none' };
  const state = readStatus(dir, request.requestId);
  if (!state) {
    if (now - Number(request.requestedAt) >= STALE_MS) {
      return { status: 'failed', error: 'the import stalled. Try again.' };
    }
    return { status: 'queued', provider: request.provider };
  }
  if (state.status === 'running') {
    const touched = Number(state.updatedAt || state.startedAt || 0);
    if (!touched || now - touched >= STALE_MS) {
      return { status: 'failed', provider: request.provider, error: 'the import stalled. Try again.' };
    }
  }
  const answer = { status: state.status, provider: request.provider };
  if (state.phase) answer.phase = state.phase;
  if (state.progress) answer.progress = state.progress;
  if (state.error) answer.error = state.error;
  if (state.status === 'completed' || state.status === 'failed') {
    const report = readReport(dir, request.requestId);
    if (report) answer.report = report;
  }
  return answer;
}

// A terminal job's sealed token is removed even if the previous worker exited
// between recording the result and erasing the token.
function discardTerminalTokens(dir) {
  let names;
  try {
    names = fs.readdirSync(path.join(dir, 'requests'));
  } catch {
    return 0;
  }
  let cleaned = 0;
  for (const name of names) {
    if (!name.endsWith('.json')) continue;
    const body = readJSON(path.join(dir, 'requests', name));
    if (!body || !validSlug(body.slug) || !validRequestId(body.requestId)) continue;
    if (!body.sealedTokens && !body.capability) continue;
    const state = readStatus(dir, body.requestId);
    if (state && (state.status === 'completed' || state.status === 'failed')) {
      discardTokens(dir, body.slug, body.requestId);
      cleaned += 1;
    }
  }
  return cleaned;
}

function mapFor(dir, slug) {
  if (!validSlug(slug)) return {};
  const body = readJSON(mapPath(dir, slug));
  if (!body || typeof body !== 'object' || Array.isArray(body)) return {};
  return body;
}

function saveMap(dir, slug, map) {
  if (!validSlug(slug)) return;
  writeJSON(mapPath(dir, slug), map);
}

// Requests, statuses and reports expire; the per-member map stays, because the
// mail markers in it are what keeps a later re-import from duplicating mail.
function prune(dir, now = Date.now()) {
  for (const area of ['requests', 'status', 'reports']) {
    let names;
    try {
      names = fs.readdirSync(path.join(dir, area));
    } catch {
      continue;
    }
    for (const name of names) {
      const file = path.join(dir, area, name);
      try {
        if (now - fs.statSync(file).mtimeMs >= TTL_MS) fs.rmSync(file, { force: true });
      } catch {
        // A file another process just removed is already gone.
      }
    }
  }
}

module.exports = {
  PROVIDERS,
  TTL_MS,
  STALE_MS,
  validSlug,
  validNamespace,
  validRequestId,
  providerOf,
  importCapability,
  capabilityValid,
  clientsFromEnv,
  loadClients,
  availableProviders,
  authorizeUrl,
  exchangeCode,
  refreshAccessToken,
  sealTokens,
  openTokens,
  requestPath,
  statusPath,
  reportPath,
  mapPath,
  cancelPath,
  markCancelled,
  clearCancelled,
  isCancelled,
  currentRequest,
  readStatus,
  readReport,
  queue,
  pendingRequests,
  claim,
  owns,
  lockOwnerOf,
  discardTokens,
  discardTerminalTokens,
  updateStatus,
  finish,
  status,
  mapFor,
  saveMap,
  prune,
};
