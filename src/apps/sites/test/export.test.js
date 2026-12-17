// The account export queue the portal writes and the seeder drains: one request
// per member, one archive per request, gone after the download or a day.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const {
  queue,
  status,
  archiveFor,
  claimArchive,
  validLogin,
  validSlug,
  TTL_MS,
} = require('../export');

const RID = 'a'.repeat(24);

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'kosmos-export-'));
}

function request(dir, slug, { requestId = RID, subject = 'sub-1', status = 'queued' } = {}) {
  fs.mkdirSync(path.join(dir, 'requests'), { recursive: true });
  fs.writeFileSync(
    path.join(dir, 'requests', `${slug}.json`),
    JSON.stringify({
      slug,
      login: `${slug}@kosmos.local`,
      subject,
      requestId,
      status,
      requestedAt: Date.now(),
    }),
  );
}

function result(dir, requestId, { status = 'ready', readyAt = Date.now(), error } = {}) {
  fs.mkdirSync(path.join(dir, 'results'), { recursive: true });
  fs.writeFileSync(
    path.join(dir, 'results', `${requestId}.json`),
    JSON.stringify({
      requestId,
      slug: 'user1',
      login: 'user1@kosmos.local',
      subject: 'sub-1',
      status,
      ...(error ? { error } : {}),
      ...(readyAt ? { readyAt } : {}),
    }),
  );
}

function ready(dir, slug, { readyAt = Date.now(), archive = true, subject = 'sub-1', requestId = RID } = {}) {
  request(dir, slug, { requestId, subject });
  result(dir, requestId, { status: 'ready', readyAt });
  if (archive) {
    fs.mkdirSync(path.join(dir, 'archives'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'archives', `${slug}-${requestId}.zip`), 'zip');
  }
  return path.join(dir, 'archives', `${slug}-${requestId}.zip`);
}

test('a login is one the platform seed could serve', () => {
  assert.equal(validLogin('ada.lovelace@kosmos.local'), true);
  assert.equal(validLogin('user1@kosmos.local'), true);
  for (const bad of ['a/../b@kosmos.local', 'Ada@kosmos.local', 'a@kosmos.local', '', 'a b@kosmos.local']) {
    assert.equal(validLogin(bad), false, bad);
  }
});

test('a slug is one DNS label and nothing that escapes the export folder', () => {
  assert.equal(validSlug('user1'), true);
  assert.equal(validSlug('ada-lovelace'), true);
  for (const bad of ['', '../etc', 'User', 'a b', 'a--b', 'a/b', 'a.b', '-a', 'a-', 'a'.repeat(59)]) {
    assert.equal(validSlug(bad), false, bad);
  }
});

test('queuing writes one request and reports it preparing', () => {
  const dir = scratch();
  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-1'), { status: 'preparing' });
  const saved = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  assert.equal(saved.slug, 'user1');
  assert.equal(saved.login, 'user1@kosmos.local');
  assert.equal(saved.subject, 'sub-1');
  assert.match(saved.requestId, /^[0-9a-f]{24}$/);
  assert.equal(saved.status, 'queued');
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'preparing' });
});

test('a second click while one is queued keeps the first request', () => {
  const dir = scratch();
  queue(dir, 'user1', 'user1@kosmos.local', 'sub-1');
  const first = fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8');
  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-1'), { status: 'preparing' });
  assert.equal(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'), first);
});

test('a ready archive stays ready until it is claimed or expires', () => {
  const dir = scratch();
  const at = Date.now();
  const archive = ready(dir, 'user1', { readyAt: at });
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), {
    status: 'ready',
    filename: 'user1.zip',
    readyAt: at,
    requestId: RID,
  });
  assert.equal(archiveFor(dir, 'user1', Date.now(), 'sub-1'), archive);

  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-1'), {
    status: 'ready',
    filename: 'user1.zip',
    readyAt: at,
    requestId: RID,
  });
  assert.equal(fs.existsSync(archive), true);
  const claimed = claimArchive(dir, 'user1', 'sub-1');
  assert.ok(claimed);
  assert.equal(fs.existsSync(archive), false);
  assert.match(path.basename(claimed), /^user1\.zip\.[0-9a-f]+\.downloading$/);
  assert.equal(
    JSON.parse(fs.readFileSync(path.join(dir, 'results', `${RID}.json`), 'utf8')).status,
    'claimed',
  );
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'none' });
  fs.rmSync(claimed, { force: true });
});

test('an expired request whose result was swept reports none', () => {
  const dir = scratch();
  request(dir, 'user1');
  const saved = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  saved.requestedAt = Date.now() - TTL_MS - 1000;
  fs.writeFileSync(path.join(dir, 'requests', 'user1.json'), JSON.stringify(saved));
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'none' });
  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-1'), { status: 'preparing' });
  const next = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  assert.notEqual(next.requestId, RID);
});

test('a stale preparation is failed and retryable', () => {
  const dir = scratch();
  request(dir, 'user1', { status: 'preparing' });
  result(dir, RID, { status: 'preparing', readyAt: 0 });
  const saved = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  saved.requestedAt = Date.now() - 5 * 60 * 1000;
  fs.writeFileSync(path.join(dir, 'requests', 'user1.json'), JSON.stringify(saved));
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), {
    status: 'failed',
    error: 'the export stalled. Try again.',
  });
  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-1'), { status: 'preparing' });
  const next = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  assert.notEqual(next.requestId, RID);
  assert.equal(fs.existsSync(path.join(dir, 'results', `${RID}.json`)), false);
});

test('a ready result without its archive is still preparing', () => {
  const dir = scratch();
  ready(dir, 'user1', { archive: false });
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'preparing' });
  assert.equal(archiveFor(dir, 'user1', Date.now(), 'sub-1'), null);
});

test('a ready archive past a day expires without touching the request slot', () => {
  const dir = scratch();
  const old = Date.now() - TTL_MS - 1000;
  const archive = ready(dir, 'user1', { readyAt: old });
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'none' });
  assert.equal(fs.existsSync(archive), false);
  assert.equal(fs.existsSync(path.join(dir, 'results', `${RID}.json`)), false);
  assert.equal(fs.existsSync(path.join(dir, 'requests', 'user1.json')), true);
});

test('a failed export reports its reason and can be retried', () => {
  const dir = scratch();
  request(dir, 'user1');
  result(dir, RID, { status: 'failed', error: 'mail unreachable', readyAt: 0 });
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), {
    status: 'failed',
    error: 'mail unreachable',
  });
  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-1'), { status: 'preparing' });
  const saved = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  assert.equal(saved.status, 'queued');
  assert.notEqual(saved.requestId, RID);
  assert.equal(fs.existsSync(path.join(dir, 'results', `${RID}.json`)), false);
});

test('one request claims the ready archive and the other gets nothing', () => {
  const dir = scratch();
  const archive = ready(dir, 'user1');
  const claimed = claimArchive(dir, 'user1', 'sub-1');
  assert.ok(claimed);
  assert.equal(fs.existsSync(archive), false);
  assert.equal(fs.existsSync(path.join(dir, 'requests', 'user1.json')), true);
  assert.equal(claimArchive(dir, 'user1', 'sub-1'), null);
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'none' });
  assert.equal(fs.existsSync(claimed), true);
  fs.rmSync(claimed, { force: true });
});

test('another account subject cannot see, claim or replace an active export', () => {
  const dir = scratch();
  const archive = ready(dir, 'user1', { subject: 'sub-1' });
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-2'), { status: 'none' });
  assert.equal(fs.existsSync(archive), true);
  assert.equal(claimArchive(dir, 'user1', 'sub-2'), null);
  assert.equal(fs.existsSync(archive), true);

  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-2'), { status: 'none' });
  assert.equal(fs.existsSync(archive), true);
  const saved = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  assert.equal(saved.subject, 'sub-1');
  assert.equal(saved.requestId, RID);
  assert.equal(
    status(dir, 'user1', Date.now(), 'sub-1').status,
    'ready',
  );

  const old = Date.now() - TTL_MS - 1000;
  fs.writeFileSync(
    path.join(dir, 'results', `${RID}.json`),
    JSON.stringify({
      requestId: RID,
      slug: 'user1',
      login: 'user1@kosmos.local',
      subject: 'sub-1',
      status: 'ready',
      readyAt: old,
    }),
  );
  assert.deepEqual(queue(dir, 'user1', 'user1@kosmos.local', 'sub-2'), { status: 'preparing' });
  assert.equal(fs.existsSync(archive), false);
  const next = JSON.parse(fs.readFileSync(path.join(dir, 'requests', 'user1.json'), 'utf8'));
  assert.equal(next.subject, 'sub-2');
  assert.notEqual(next.requestId, RID);
});

test('a claimed archive is stamped as fresh for the cleanup sweep', () => {
  const dir = scratch();
  const old = Date.now() - 2 * 60 * 60 * 1000;
  const archive = ready(dir, 'user1', { readyAt: old });
  fs.utimesSync(archive, new Date(old), new Date(old));
  const claimed = claimArchive(dir, 'user1', 'sub-1');
  assert.ok(claimed);
  assert.ok(Date.now() - fs.statSync(claimed).mtimeMs < 5000);
  fs.rmSync(claimed, { force: true });
});

test('no request is none, and a bad slug never touches the filesystem', () => {
  const dir = scratch();
  assert.deepEqual(status(dir, 'user1'), { status: 'none' });
  assert.deepEqual(status(dir, '../etc'), { status: 'none' });
  assert.equal(archiveFor(dir, '../etc'), null);
  assert.deepEqual(queue(dir, '../etc', 'x'), { error: 'slug' });
  assert.equal(fs.existsSync(path.join(dir, 'requests')), false);
});
