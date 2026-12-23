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
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-export-'));
}

function requestFile(dir, slug, requestId = RID) {
  return path.join(dir, 'requests', `${slug}.${requestId}.json`);
}

function requestFiles(dir, slug = 'user1') {
  const folder = path.join(dir, 'requests');
  if (!fs.existsSync(folder)) return [];
  return fs
    .readdirSync(folder)
    .filter((name) => name.startsWith(`${slug}.`) && name.endsWith('.json'))
    .map((name) => path.join(folder, name))
    .sort();
}

function onlyRequest(dir, slug = 'user1') {
  const files = requestFiles(dir, slug);
  assert.equal(files.length, 1, files.join(', '));
  return { file: files[0], body: JSON.parse(fs.readFileSync(files[0], 'utf8')) };
}

function request(dir, slug, { requestId = RID, subject = 'sub-1', status = 'queued' } = {}) {
  const requestedAt = Date.now();
  fs.mkdirSync(path.join(dir, 'requests'), { recursive: true });
  fs.writeFileSync(
    requestFile(dir, slug, requestId),
    JSON.stringify({
      slug,
      login: `${slug}@talos-cloud.local`,
      subject,
      requestId,
      status,
      requestedAt,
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
      login: 'user1@talos-cloud.local',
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
  assert.equal(validLogin('ada.lovelace@talos-cloud.local'), true);
  assert.equal(validLogin('user1@talos-cloud.local'), true);
  for (const bad of ['a/../b@talos-cloud.local', 'Ada@talos-cloud.local', 'a@talos-cloud.local', '', 'a b@talos-cloud.local']) {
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

test('queuing writes one immutable request and reports it preparing', () => {
  const dir = scratch();
  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1'), { status: 'preparing' });
  const { file, body: saved } = onlyRequest(dir);
  assert.match(path.basename(file), /^user1\.[0-9a-f]{24}\.json$/);
  assert.equal(saved.slug, 'user1');
  assert.equal(saved.login, 'user1@talos-cloud.local');
  assert.equal(saved.subject, 'sub-1');
  assert.match(saved.requestId, /^[0-9a-f]{24}$/);
  assert.equal(path.basename(file), `user1.${saved.requestId}.json`);
  assert.equal(saved.status, 'queued');
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'preparing' });
});

test('the newest request wins deterministically when two bodies coexist', () => {
  const dir = scratch();
  const first = '1'.repeat(24);
  const second = '2'.repeat(24);
  const now = Date.now();
  request(dir, 'user1', { requestId: first, subject: 'sub-1' });
  const firstBody = JSON.parse(fs.readFileSync(requestFile(dir, 'user1', first), 'utf8'));
  firstBody.requestedAt = now;
  fs.writeFileSync(requestFile(dir, 'user1', first), JSON.stringify(firstBody));
  request(dir, 'user1', { requestId: second, subject: 'sub-2' });
  const secondBody = JSON.parse(fs.readFileSync(requestFile(dir, 'user1', second), 'utf8'));
  secondBody.requestedAt = now + 1000;
  fs.writeFileSync(requestFile(dir, 'user1', second), JSON.stringify(secondBody));
  assert.equal(status(dir, 'user1', now + 2000, 'sub-2').status, 'preparing');
  assert.equal(status(dir, 'user1', now + 2000, 'sub-1').status, 'none');
});

test('a second click while one is queued keeps the first request', () => {
  const dir = scratch();
  queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1');
  const { file, body: first } = onlyRequest(dir);
  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1'), { status: 'preparing' });
  const after = onlyRequest(dir);
  assert.equal(after.file, file);
  assert.deepEqual(after.body, first);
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

  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1'), {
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
  const { file } = onlyRequest(dir);
  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  saved.requestedAt = Date.now() - TTL_MS - 1000;
  fs.writeFileSync(file, JSON.stringify(saved));
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), { status: 'none' });
  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1'), { status: 'preparing' });
  const next = onlyRequest(dir);
  assert.notEqual(next.body.requestId, RID);
  assert.notEqual(next.file, file);
  assert.equal(fs.existsSync(file), false);
});

test('a stale preparation is failed and retryable', () => {
  const dir = scratch();
  request(dir, 'user1', { status: 'preparing' });
  result(dir, RID, { status: 'preparing', readyAt: 0 });
  const { file } = onlyRequest(dir);
  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  saved.requestedAt = Date.now() - 5 * 60 * 1000;
  fs.writeFileSync(file, JSON.stringify(saved));
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), {
    status: 'failed',
    error: 'the export stalled. Try again.',
  });
  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1'), { status: 'preparing' });
  const next = onlyRequest(dir);
  assert.notEqual(next.body.requestId, RID);
  assert.notEqual(next.file, file);
  assert.equal(fs.existsSync(path.join(dir, 'results', `${RID}.json`)), false);
});

test('a queue replacement removes the old immutable request and its files', () => {
  const dir = scratch();
  const old = Date.now() - TTL_MS - 1000;
  const archive = ready(dir, 'user1', { requestId: RID, readyAt: old });
  assert.ok(fs.existsSync(archive));
  queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1');
  const { file, body } = onlyRequest(dir);
  assert.notEqual(body.requestId, RID);
  assert.equal(fs.existsSync(requestFile(dir, 'user1', RID)), false);
  assert.equal(fs.existsSync(archive), false);
  assert.equal(fs.existsSync(path.join(dir, 'results', `${RID}.json`)), false);
  assert.equal(fs.existsSync(file), true);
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
  assert.equal(fs.existsSync(requestFile(dir, 'user1', RID)), true);
});

test('a failed export reports its reason and can be retried', () => {
  const dir = scratch();
  request(dir, 'user1');
  result(dir, RID, { status: 'failed', error: 'mail unreachable', readyAt: 0 });
  assert.deepEqual(status(dir, 'user1', Date.now(), 'sub-1'), {
    status: 'failed',
    error: 'mail unreachable',
  });
  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-1'), { status: 'preparing' });
  const { file, body: saved } = onlyRequest(dir);
  assert.equal(saved.status, 'queued');
  assert.notEqual(saved.requestId, RID);
  assert.equal(fs.existsSync(file), true);
  assert.equal(fs.existsSync(path.join(dir, 'results', `${RID}.json`)), false);
});

test('one request claims the ready archive and the other gets nothing', () => {
  const dir = scratch();
  const archive = ready(dir, 'user1');
  const claimed = claimArchive(dir, 'user1', 'sub-1');
  assert.ok(claimed);
  assert.equal(fs.existsSync(archive), false);
  assert.equal(fs.existsSync(requestFile(dir, 'user1', RID)), true);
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

  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-2'), { status: 'none' });
  assert.equal(fs.existsSync(archive), true);
  const { body: saved } = onlyRequest(dir);
  assert.equal(saved.subject, 'sub-1');
  assert.equal(saved.requestId, RID);
  assert.equal(status(dir, 'user1', Date.now(), 'sub-1').status, 'ready');

  const old = Date.now() - TTL_MS - 1000;
  fs.writeFileSync(
    path.join(dir, 'results', `${RID}.json`),
    JSON.stringify({
      requestId: RID,
      slug: 'user1',
      login: 'user1@talos-cloud.local',
      subject: 'sub-1',
      status: 'ready',
      readyAt: old,
    }),
  );
  assert.deepEqual(queue(dir, 'user1', 'user1@talos-cloud.local', 'sub-2'), { status: 'preparing' });
  assert.equal(fs.existsSync(archive), false);
  const next = onlyRequest(dir);
  assert.equal(next.body.subject, 'sub-2');
  assert.notEqual(next.body.requestId, RID);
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
