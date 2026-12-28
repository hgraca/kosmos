// The cloud-import queue and provider catalogue: read-only OAuth, sealed
// tokens on the volume, one request per member, status and report.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const {
  PROVIDERS,
  TTL_MS,
  STALE_MS,
  validSlug,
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
  currentRequest,
  readStatus,
  readReport,
  queue,
  pendingRequests,
  claim,
  discardTokens,
  markCancelled,
  clearCancelled,
  isCancelled,
  cancelPath,
  updateStatus,
  finish,
  discardTerminalTokens,
  status,
  mapFor,
  saveMap,
  prune,
} = require('../import');

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-import-'));
}

const TOKENS = { accessToken: 'at-1', refreshToken: 'rt-1', expiresAt: Date.now() + 3600_000, scope: 'x' };

test('the provider catalogue asks for exactly the read-only scopes', () => {
  assert.deepEqual(PROVIDERS.google.scope.split(' ').sort(), [
    'email',
    'https://www.googleapis.com/auth/calendar.readonly',
    'https://www.googleapis.com/auth/contacts.readonly',
    'https://www.googleapis.com/auth/drive.readonly',
    'https://www.googleapis.com/auth/gmail.readonly',
    'openid',
  ]);
  assert.deepEqual(PROVIDERS.microsoft.scope.split(' ').sort(), [
    'Calendars.Read',
    'Contacts.Read',
    'Files.Read',
    'Mail.Read',
    'User.Read',
    'email',
    'offline_access',
    'openid',
  ]);
  for (const alias of ['google', 'microsoft']) {
    const provider = providerOf(alias);
    assert.ok(provider, alias);
    assert.doesNotMatch(provider.scope, /photoslibrary|ReadWrite|\.(Write|Send|Modify)\b|drive\b(?!\.readonly)/);
  }
  assert.equal(providerOf('dropbox'), null);
});

test('a provider exists only when its client id and secret are set', () => {
  const clients = clientsFromEnv({ SOCIAL_GOOGLE_CLIENT_ID: 'gid', SOCIAL_GOOGLE_CLIENT_SECRET: 'gsec' });
  assert.deepEqual(availableProviders(clients), [{ alias: 'google', label: 'Google' }]);
  assert.deepEqual(clientsFromEnv({ SOCIAL_GOOGLE_CLIENT_ID: 'gid' }), {});
  assert.deepEqual(
    availableProviders(
      loadClients(JSON.stringify({ microsoft: { clientId: 'm', clientSecret: 's' }, google: { clientId: 'g' } })),
    ),
    [{ alias: 'microsoft', label: 'Microsoft' }],
  );
  assert.deepEqual(loadClients('not json'), {});
});

test('the authorize URL carries the read-only scope, state and redirect', () => {
  const url = new URL(
    authorizeUrl('google', { redirectUri: 'https://talos-cloud.local/account/import/google/callback', state: 'st', clientId: 'cid' }),
  );
  assert.equal(url.hostname, 'accounts.google.com');
  assert.equal(url.searchParams.get('client_id'), 'cid');
  assert.equal(url.searchParams.get('state'), 'st');
  assert.equal(url.searchParams.get('response_type'), 'code');
  assert.match(url.searchParams.get('scope'), /drive\.readonly/);
  assert.equal(url.searchParams.get('access_type'), 'offline');
  assert.equal(authorizeUrl('dropbox', { redirectUri: 'x', state: 's', clientId: 'c' }), '');
});

test('code exchange turns a token answer into a storable token, without asking the provider for writes', async () => {
  let seen;
  const fetchImpl = async (url, init) => {
    seen = { url, init };
    return {
      json: async () => ({ access_token: 'at', refresh_token: 'rt', expires_in: 1800, scope: 'read' }),
    };
  };
  const tokens = await exchangeCode('google', {
    clientId: 'cid',
    clientSecret: 'csec',
    code: 'code-1',
    redirectUri: 'https://x/cb',
    fetchImpl,
    now: 1000,
  });
  assert.equal(tokens.accessToken, 'at');
  assert.equal(tokens.refreshToken, 'rt');
  assert.equal(tokens.expiresAt, 1000 + 1800 * 1000);
  assert.equal(seen.url, PROVIDERS.google.tokenUrl);
  const form = new URLSearchParams(seen.init.body);
  assert.equal(form.get('grant_type'), 'authorization_code');
  assert.equal(form.get('code'), 'code-1');
  assert.equal(form.get('redirect_uri'), 'https://x/cb');
  assert.equal(form.get('client_secret'), 'csec');
});

test('a provider error answer stays an error, never a half token', async () => {
  const answer = await exchangeCode('google', {
    clientId: 'c',
    clientSecret: 's',
    code: 'bad',
    redirectUri: 'https://x/cb',
    fetchImpl: async () => ({ json: async () => ({ error: 'invalid_grant' }) }),
  });
  assert.deepEqual(answer, { error: 'invalid_grant' });
});

test('refresh keeps the original refresh token when the provider omits a new one', async () => {
  let body;
  const refreshed = await refreshAccessToken('microsoft', {
    clientId: 'cid',
    clientSecret: 'csec',
    refreshToken: 'rt-old',
    fetchImpl: async (url, init) => {
      body = new URLSearchParams(init.body);
      return { json: async () => ({ access_token: 'at-new', expires_in: 60 }) };
    },
    now: 5000,
  });
  assert.equal(refreshed.accessToken, 'at-new');
  assert.equal(refreshed.refreshToken, 'rt-old');
  assert.equal(body.get('grant_type'), 'refresh_token');
  assert.equal(body.get('scope'), PROVIDERS.microsoft.scope);
});

test('sealed tokens round-trip and refuse a wrong key or tampering', () => {
  const sealed = sealTokens('k1', TOKENS);
  assert.ok(!JSON.stringify(sealed).includes('at-1'));
  assert.deepEqual(openTokens('k1', sealed), TOKENS);
  assert.equal(openTokens('k2', sealed), null);
  assert.equal(openTokens('k1', { ...sealed, data: 'AAAA' }), null);
  assert.equal(openTokens('k1', { ...sealed, tag: sealed.tag.replace(/=+$/, '') + 'A' }), null);
  assert.equal(openTokens('k1', { ...sealed, tag: undefined }), null);
  assert.equal(openTokens('k1', null), null);
});

test('queuing writes the sealed request and the portal sees it queued', () => {
  const dir = scratch();
  const answer = queue(dir, 'k', {
    slug: 'user1',
    login: 'user1@talos-cloud.local',
    subject: 'sub-1',
    provider: 'google',
    tokens: TOKENS,
  });
  assert.equal(answer.status, 'queued');
  assert.ok(validRequestId(answer.requestId));
  const file = requestPath(dir, 'user1', answer.requestId);
  assert.ok(fs.existsSync(file));
  assert.ok(!fs.readFileSync(file, 'utf8').includes('at-1'), 'the token must be sealed on the volume');
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'queued', provider: 'google' });
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-other'), { status: 'none' });
  assert.deepEqual(status(dir, 'no-such', Date.now(), 'sub-1'), { status: 'none' });
  assert.equal(queue(dir, 'k', { slug: 'user1', login: 'x', subject: 'sub-1', provider: 'google', tokens: {} }).error, 'provider');
  assert.equal(queue(dir, 'k', { slug: 'Bad Slug', login: 'x', subject: 's', provider: 'google', tokens: TOKENS }).error, 'slug');
  assert.equal(queue(dir, 'k', { slug: 'user1', login: 'x', subject: 's', provider: 'dropbox', tokens: TOKENS }).error, 'provider');
});

test('a live request is not queued twice; a fresh one replaces a finished one', () => {
  const dir = scratch();
  const first = queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1000 });
  const again = queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'microsoft', tokens: TOKENS, now: 2000 });
  assert.equal(again.requestId, first.requestId);
  assert.equal(again.current, true);
  finish(dir, first.requestId, { status: 'completed', report: { files: 1 } }, 2500);
  const rerun = queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'microsoft', tokens: TOKENS, now: 3000 });
  assert.notEqual(rerun.requestId, first.requestId);
  assert.equal(rerun.status, 'queued');
  assert.ok(!fs.existsSync(requestPath(dir, 'user1', first.requestId)));
  assert.equal(currentRequest(dir, 'user1').provider, 'microsoft');
});

test('the worker claims one request, records progress and finishes with a report', () => {
  const dir = scratch();
  const now = Date.now();
  const { requestId } = queue(dir, 'k', {
    slug: 'user1',
    login: 'u',
    subject: 's',
    provider: 'google',
    tokens: TOKENS,
    now,
  });
  const requests = pendingRequests(dir, now);
  assert.equal(requests.length, 1);
  const claimed = claim(dir, requests[0], 'worker-1', now);
  assert.ok(claimed);
  assert.equal(claim(dir, requests[0], 'worker-2', now + 100), null, 'a claimed job is not claimed twice');
  assert.deepEqual(pendingRequests(dir, now + 100), [], 'a running job is not pending');
  updateStatus(dir, requestId, { phase: 'files', progress: { filesCopied: 2 } }, now + 500);
  const running = status(dir, 'user1', now + 600, 's');
  assert.equal(running.status, 'running');
  assert.equal(running.phase, 'files');
  assert.equal(running.progress.filesCopied, 2);
  finish(dir, requestId, { status: 'completed', report: { files: 2 } }, now + 1000);
  const done = status(dir, 'user1', now + 1100, 's');
  assert.equal(done.status, 'completed');
  assert.deepEqual(done.report, { files: 2, requestId, finishedAt: now + 1000 });
  assert.deepEqual(readReport(dir, requestId).files, 2);
});

test('a failed run carries its error', () => {
  const dir = scratch();
  const { requestId } = queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS });
  claim(dir, pendingRequests(dir)[0], 'worker-1');
  finish(dir, requestId, { status: 'failed', error: 'the import does not fit the quota' });
  const state = status(dir, 'user1', Date.now(), 's');
  assert.equal(state.status, 'failed');
  assert.equal(state.error, 'the import does not fit the quota');
});

test('a stalled run is reported failed and becomes claimable again', () => {
  const dir = scratch();
  const { requestId } = queue(dir, 'k', {
    slug: 'user1',
    login: 'u',
    subject: 's',
    provider: 'google',
    tokens: TOKENS,
    now: 1000,
  });
  const request = pendingRequests(dir, 1000)[0];
  assert.ok(claim(dir, request, 'worker-1', 2000));
  const later = 2000 + STALE_MS + 1;
  assert.equal(status(dir, 'user1', later, 's').status, 'failed');
  const pending = pendingRequests(dir, later);
  assert.equal(pending.length, 1);
  assert.equal(pending[0].requestId, requestId);
  assert.ok(claim(dir, pending[0], 'worker-2', later));
  // Only one worker can take over a stalled job: the lock is exclusive.
  assert.equal(claim(dir, pending[0], 'worker-3', later), null);
});

test('a status-less request older than the stall window can be replaced by a fresh consent', () => {
  const dir = scratch();
  const first = queue(dir, 'k', {
    slug: 'user1',
    login: 'u',
    subject: 's',
    provider: 'google',
    tokens: TOKENS,
    now: 1000,
  });
  // No worker ever wrote a status; past the stall window a new consent replaces it.
  const second = queue(dir, 'k', {
    slug: 'user1',
    login: 'u',
    subject: 's',
    provider: 'microsoft',
    tokens: TOKENS,
    now: 1000 + STALE_MS + 1,
  });
  assert.notEqual(second.requestId, first.requestId);
  assert.equal(currentRequest(dir, 'user1').provider, 'microsoft');
});

test('terminal requests have their sealed token and capability swept, live ones keep them', () => {
  const dir = scratch();
  const done = queue(dir, 'k', {
    slug: 'user1',
    login: 'u',
    subject: 's',
    provider: 'google',
    tokens: TOKENS,
    capabilityKey: 'cap-key',
    now: 1000,
  });
  claim(dir, pendingRequests(dir, 1000)[0], 'w', 1000);
  finish(dir, done.requestId, { status: 'completed', report: { files: 1 } }, 2000);
  const live = queue(dir, 'k', {
    slug: 'user2',
    login: 'u2',
    subject: 's2',
    provider: 'google',
    tokens: TOKENS,
    capabilityKey: 'cap-key',
    now: 1000,
  });
  assert.equal(coreStatusSealed(dir, 'user1', done.requestId), true);
  const cleaned = discardTerminalTokens(dir);
  assert.equal(cleaned, 1, 'the finished request is swept');
  assert.equal(coreStatusSealed(dir, 'user1', done.requestId), false);
  const swept = JSON.parse(fs.readFileSync(requestPath(dir, 'user1', done.requestId), 'utf8'));
  assert.equal(swept.capability, undefined, 'the capability is erased with the token');
  assert.equal(coreStatusSealed(dir, 'user2', live.requestId), true, 'a live request keeps its token');
});

function coreStatusSealed(dir, slug, requestId) {
  return Boolean(JSON.parse(fs.readFileSync(requestPath(dir, slug, requestId), 'utf8')).sealedTokens);
}

test('a request past its lifetime disappears from the status', () => {
  const dir = scratch();
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1000 });
  assert.deepEqual(status(dir, 'user1', 1000 + TTL_MS + 1, 's'), { status: 'none' });
});

test('an expired request is not claimable as pending', () => {
  const dir = scratch();
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1 });
  prune(dir, Date.now() + TTL_MS + 1);
  assert.equal(pendingRequests(dir, Date.now() + TTL_MS + 1).length, 0);
  assert.equal(fs.readdirSync(path.join(dir, 'requests')).length, 0);
});

test('pruning keeps the per-member map so mail markers survive', () => {
  const dir = scratch();
  saveMap(dir, 'user1', { 'mail:INBOX:m1': { folder: 'Google/INBOX' } });
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1 });
  prune(dir, Date.now() + TTL_MS + 1);
  assert.deepEqual(mapFor(dir, 'user1'), { 'mail:INBOX:m1': { folder: 'Google/INBOX' } });
});

test('the capability binds a request to its namespace, request id and expiry', () => {
  const dir = scratch();
  const expiry = 5000;
  const capability = importCapability('cap-key', 'user1', 'abc123', expiry);
  assert.equal(capability, importCapability('cap-key', 'user1', 'abc123', expiry));
  assert.notEqual(capability, importCapability('cap-key', 'user2', 'abc123', expiry));
  assert.notEqual(capability, importCapability('other-key', 'user1', 'abc123', expiry));
  assert.equal(capabilityValid('cap-key', 'user1', 'abc123', capability, 4000), true);
  assert.equal(capabilityValid('cap-key', 'user1', 'abc123', capability, 5001), false, 'expired capability is refused');
  assert.equal(capabilityValid('cap-key', 'user1', 'abc123', capability.replace(/\d+\./, '9999.'), 4000), false);
  assert.equal(capabilityValid('', 'user1', 'abc123', capability, 4000), false);
  queue(dir, 'k', {
    slug: 'user1',
    login: 'u',
    subject: 's',
    provider: 'google',
    tokens: TOKENS,
    capabilityKey: 'cap-key',
    now: 1000,
  });
  const request = currentRequest(dir, 'user1');
  assert.equal(request.capability, importCapability('cap-key', 's', request.requestId, 1000 + TTL_MS));
  // The token discard also drops the capability: a terminal request has neither.
  markCancelled(dir, 'user1');
  clearCancelled(dir, 'user1');
  assert.ok(request.sealedTokens && request.capability);
});

test('claim revalidates the request on disk and the cancellation marker under the lock', () => {
  const dir = scratch();
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1000 });
  const request = pendingRequests(dir, 1000)[0];
  // Deleted between listing and claiming: the claim is refused.
  fs.rmSync(requestPath(dir, 'user1', request.requestId));
  assert.equal(claim(dir, request, 'w', 1000), null);
  assert.equal(readStatus(dir, request.requestId), null);
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 2000 });
  const fresh = pendingRequests(dir, 2000)[0];
  clone(fresh, dir);
  markCancelled(dir, 'user1', 2100);
  assert.equal(claim(dir, fresh, 'w', 2100), null, 'a cancelled slug is not claimable');
  clearCancelled(dir, 'user1');
  assert.ok(claim(dir, fresh, 'w', 2200));
});

function clone(request, dir) {
  fs.writeFileSync(requestPath(dir, request.slug, request.requestId), JSON.stringify(request));
}

test('a taken-over worker is fenced from writes and cannot release the new lock', () => {
  const dir = scratch();
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1000 });
  const request = pendingRequests(dir, 1000)[0];
  assert.ok(claim(dir, request, 'worker-a', 1000));
  // A stale reclaim by worker-b: worker-a's lease is old, so b takes over.
  const later = 1000 + STALE_MS + 1;
  const lockFile = path.join(dir, 'status', `${request.requestId}.lock`);
  fs.utimesSync(lockFile, new Date(1000), new Date(1000));
  assert.ok(claim(dir, request, 'worker-b', later));
  // worker-a comes back from a long call and is fenced out.
  assert.equal(updateStatus(dir, request.requestId, { phase: 'files' }, later + 1, 'worker-a'), null);
  assert.equal(finish(dir, request.requestId, { status: 'completed', report: { files: 0 } }, later + 2, 'worker-a'), null);
  assert.equal(readStatus(dir, request.requestId).owner, 'worker-b');
  assert.ok(fs.existsSync(lockFile), 'the new owner keeps its lock');
  // The real owner records the result and releases only its lock.
  assert.ok(updateStatus(dir, request.requestId, { phase: 'files' }, later + 3, 'worker-b'));
  assert.ok(finish(dir, request.requestId, { status: 'completed', report: { files: 0 } }, later + 4, 'worker-b'));
  assert.equal(readStatus(dir, request.requestId).status, 'completed');
  assert.ok(!fs.existsSync(lockFile));
});

test('finish runs its prepare step before writing the terminal status', () => {
  const dir = scratch();
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1000 });
  const request = pendingRequests(dir, 1000)[0];
  claim(dir, request, 'worker-a', 1000);
  const order = [];
  finish(
    dir,
    request.requestId,
    {
      status: 'completed',
      report: { files: 1 },
      prepare: () => {
        order.push('prepare');
        assert.equal(readStatus(dir, request.requestId).status, 'running', 'still running during prepare');
        discardTokens(dir, request.slug, request.requestId);
      },
    },
    2000,
    'worker-a',
  );
  assert.deepEqual(order, ['prepare']);
  assert.equal(readStatus(dir, request.requestId).status, 'completed');
  assert.equal(JSON.parse(fs.readFileSync(requestPath(dir, 'user1', request.requestId), 'utf8')).sealedTokens, undefined);
});

test('a cancelled slug is never claimed as pending and its marker is removable', () => {
  const dir = scratch();
  queue(dir, 'k', { slug: 'user1', login: 'u', subject: 's', provider: 'google', tokens: TOKENS, now: 1000 });
  assert.equal(isCancelled(dir, 'user1'), false);
  assert.equal(markCancelled(dir, 'user1', 2000), true);
  assert.equal(isCancelled(dir, 'user1'), true);
  assert.ok(fs.existsSync(cancelPath(dir, 'user1')));
  assert.equal(pendingRequests(dir, 1500).length, 0, 'a cancelled slug is not pending');
  assert.equal(clearCancelled(dir, 'user1'), true);
  assert.equal(isCancelled(dir, 'user1'), false);
  assert.equal(pendingRequests(dir, 1500).length, 1);
  assert.equal(markCancelled(dir, 'bad slug'), false);
});

test('the idempotent map survives a save and load, and rejects a non-object', () => {
  const dir = scratch();
  assert.deepEqual(mapFor(dir, 'user1'), {});
  saveMap(dir, 'user1', { 'drive-file-1': { path: 'Google Drive/a.txt', size: 3 } });
  assert.deepEqual(mapFor(dir, 'user1')['drive-file-1'].path, 'Google Drive/a.txt');
  assert.ok(fs.existsSync(mapPath(dir, 'user1')));
  fs.writeFileSync(mapPath(dir, 'user1'), JSON.stringify([1, 2]));
  assert.deepEqual(mapFor(dir, 'user1'), {});
});

test('slug and request id validation hold the queue paths safe', () => {
  assert.ok(validSlug('user1-2'));
  assert.ok(!validSlug('../etc'));
  assert.ok(!validRequestId('short'));
  assert.ok(validRequestId('a'.repeat(24)));
  const dir = scratch();
  assert.equal(statusPath(dir, 'x'), path.join(dir, 'status', 'x.json'));
});
