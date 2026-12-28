// The importer job: files, conversion, mail, calendar and contacts, the quota
// pre-check and running cap, idempotent re-runs and token discard.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const core = require('../import');
const {
  processJob,
  pollOnce,
  configFromEnv,
  reportOf,
  notificationText,
  mintBucketCredentials,
  releaseBucketCredentials,
  readBucketUsage,
  safeDestinationPath,
} = require('../import-worker');

const KEY = 'import-key';
const NS = '550e8400-e29b-41d4-a716-446655440000';

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-import-worker-'));
}

function baseConfig(dir, extra = {}) {
  return {
    dir,
    key: KEY,
    port: 0,
    pollMs: 100000,
    clients: { google: { clientId: 'gid', clientSecret: 'gsec' }, microsoft: { clientId: 'mid', clientSecret: 'msec' } },
    garageS3Url: 'http://garage:3900',
    storageUrl: '',
    storageToken: '',
    namespace: 'talos-cloud',
    nextcloudUrl: 'http://nextcloud:8080',
    quotaDefault: 10 * 1024 ** 3,
    imap: { host: 'smtp4dev', port: 1143, secure: false, user: '', password: '', shared: true },
    mail: { host: '', port: 1025, from: 'Talos Cloud <no-reply@talos-cloud.local>' },
    ...extra,
  };
}

function queueRequest(dir, { slug = 'user1', login = 'user1@talos-cloud.local', provider = 'google', now = Date.now(), tokens, capabilityKey = '' } = {}) {
  return core.queue(dir, KEY, {
    slug,
    login,
    subject: 'sub-1',
    provider,
    tokens: tokens || { accessToken: 'at', refreshToken: 'rt', expiresAt: now + 3600_000, scope: 'read' },
    capabilityKey,
    now,
  });
}

function fakeDeps({ items, downloads, convert, usage, mail, calendars, contacts, refreshAnswer } = {}) {
  const puts = [];
  const deletes = [];
  const created = [];
  const appended = [];
  const events = [];
  const cards = [];
  const revoked = [];
  const revokedCapabilities = [];
  const notifications = [];
  const released = [];
  const provider = {
    driveItems: async () => items || [],
    driveTree: (list) => list,
    download: async (item) => downloads[item.id],
    mailFolders: async () => (mail && mail.folders) || [],
    mailMessages: async (folderId) => ((mail && mail.messages) || {})[folderId] || [],
    calendars: async () => calendars || [],
    contacts: async () => contacts || [],
  };
  return {
    puts,
    deletes,
    created,
    appended,
    events,
    cards,
    revoked,
    revokedCapabilities,
    notifications,
    released,
    deps: {
      now: () => Date.now(),
      owner: 'test-worker',
      fetchImpl: async () => ({ ok: true, status: 200, json: async () => refreshAnswer || {} }),
      providerFactory: () => provider,
      convert: convert || (async (bytes, name) => ({ ok: true, converted: false, bytes, name })),
      imapConnect: async () => ({
        create: async (folder) => created.push(folder),
        append: async (folder, raw, options) => appended.push({ folder, raw, options }),
        logout: async () => {},
      }),
      s3For: () => ({
        put: async (key, body, mime) => {
          puts.push({ key, body, mime });
          return { answer: { ok: true, headers: { get: (name) => (name === 'etag' ? '"etag-1"' : null) } } };
        },
        delete: async (key) => {
          deletes.push(key);
          return { answer: { ok: true } };
        },
      }),
      bucketCredentials: async () => ({ accessKeyId: 'ak', secretAccessKey: 'sk', bucket: `${NS}-default` }),
      objectExists: async () => ({ exists: false, etag: '' }),
      revokeCapability: async (slug, requestId, capability) => {
        revokedCapabilities.push({ slug, requestId, capability });
        return true;
      },
      releaseCredentials: async (slug, key) => {
        released.push({ slug, key });
        return true;
      },
      bucketUsage: async () => usage || { used: 0, quota: 10 * 1024 ** 3 },
      mintAppPassword: async () => ({ token: 'app-token' }),
      revokeJobTokens: async () => ({ revoked: 0 }),
      revokeAppPassword: async (args) => {
        revoked.push(args);
        return { revoked: true };
      },
      nextcloudFor: () => ({
        defaultCalendar: async () => ({ href: '/remote.php/dav/calendars/user1/personal/' }),
        defaultAddressBook: async () => ({ href: '/remote.php/dav/addressbooks/users/user1/contacts/' }),
        putEvent: async (href, id, ics) => events.push({ href, id, ics }),
        putContact: async (href, id, card) => cards.push({ href, id, card }),
      }),
      notify: async (to, message) => notifications.push({ to, message }),
    },
  };
}

const ITEMS = [
  { id: 'a', path: 'Google Drive/Docs/report.docx', name: 'report.docx', mimeType: 'application/msword-word', size: 10, modifiedTime: 't1' },
  { id: 'b', path: 'Google Drive/notes.txt', name: 'notes.txt', mimeType: 'text/plain', size: 5, modifiedTime: 't2' },
  { id: 'c', path: 'Google Drive/broken.docx', name: 'broken.docx', mimeType: 'application/msword-word', size: 8, modifiedTime: 't3' },
];

function convertSome(bytes, name) {
  if (name.includes('broken')) return { ok: false, error: 'corrupt document' };
  if (name.endsWith('.docx')) {
    return {
      ok: true,
      converted: true,
      bytes: Buffer.from('odt'),
      name: name.replace(/\.docx$/, '.odt'),
      mimeType: 'application/vnd.oasis.opendocument.text',
    };
  }
  return { ok: true, converted: false, bytes, name };
}

test('a full job copies files, converts what it can, skips failures, writes mail and groupware', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const q = queueRequest(dir);
  const fake = fakeDeps({
    items: ITEMS,
    downloads: { a: { bytes: Buffer.from('docx-bytes'), mimeType: 'application/msword-word' }, b: { bytes: Buffer.from('hello'), mimeType: 'text/plain' }, c: { bytes: Buffer.from('bad'), mimeType: 'application/msword-word' } },
    convert: convertSome,
    mail: { folders: [{ id: 'INBOX', path: 'Google/INBOX' }], messages: { INBOX: [{ id: 'm1', raw: Buffer.from('Subject: Hi\r\n\r\nHello\r\n') }] } },
    calendars: [{ id: 'cal', name: 'Primary', events: ['BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n'] }],
    contacts: ['BEGIN:VCARD\r\nEND:VCARD\r\n'],
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');

  assert.deepEqual(fake.puts.map((put) => put.key), ['Google Drive/Docs/report.odt', 'Google Drive/notes.txt']);
  assert.equal(fake.puts[0].mime, 'application/vnd.oasis.opendocument.text');
  assert.deepEqual(fake.created, ['Google/INBOX']);
  assert.equal(fake.appended.length, 1);
  assert.equal(fake.appended[0].folder, 'Google/INBOX');
  assert.equal(fake.events.length, 1);
  assert.equal(fake.cards.length, 1);
  assert.equal(fake.revoked.length, 1);
  assert.equal(fake.revoked[0].uid, 'user1@talos-cloud.local');
  assert.match(fake.revoked[0].name, /^talos-import-[0-9a-f]{24}-[0-9a-f]{8}$/, 'one app password name per attempt');

  assert.deepEqual(fake.released, [{ slug: 'user1', key: 'ak' }], 'the temporary storage key is deleted');
  assert.equal(fake.notifications.length, 1);
  assert.match(fake.notifications[0].message.subject, /finished/);

  const state = core.status(dir, 'user1', Date.now(), 'sub-1');
  assert.equal(state.status, 'completed');
  assert.equal(state.report.files.total, 3);
  assert.equal(state.report.files.copied, 2);
  assert.equal(state.report.files.converted, 1);
  assert.equal(state.report.files.failed, 1);
  assert.equal(state.report.files.bytes, 3 + 5);
  assert.equal(state.report.mail.messages, 1);
  assert.equal(state.report.calendar.events, 1);
  assert.equal(state.report.contacts.count, 1);
  assert.equal(state.report.conversionFailures.length, 1);
  assert.equal(state.report.conversionFailures[0].path, 'Google Drive/broken.docx');
  assert.equal(state.report.conversionFailures[0].reason, 'corrupt document');
  const stored = JSON.parse(fs.readFileSync(core.requestPath(dir, 'user1', q.requestId), 'utf8'));
  assert.equal(stored.sealedTokens, undefined, 'the sealed token is discarded');
  assert.ok(core.mapFor(dir, 'user1').a, 'the idempotent map is saved');
  assert.equal(core.mapFor(dir, 'user1').c, undefined, 'a failed conversion is not mapped as imported');
});

test('an import that does not fit the free quota is refused before anything is copied', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({
    items: ITEMS,
    downloads: {},
    convert: convertSome,
    usage: { used: 10, quota: 20 },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'failed');
  assert.equal(fake.puts.length, 0);
  assert.equal(fake.appended.length, 0);
  const state = core.status(dir, 'user1', Date.now(), 'sub-1');
  assert.equal(state.status, 'failed');
  assert.match(state.error, /does not fit/);
  assert.equal(state.report.quota.limit, 20);
  assert.equal(state.report.quota.used, 10);
  assert.equal(state.report.quota.reached, true);
});

test('the running cap stops copying when the quota is hit mid-way and reports it', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const items = [
    { id: 'a', path: 'Google Drive/a.txt', name: 'a.txt', mimeType: 'text/plain', size: 0, modifiedTime: 't1' },
    { id: 'b', path: 'Google Drive/b.txt', name: 'b.txt', mimeType: 'text/plain', size: 0, modifiedTime: 't2' },
    { id: 'c', path: 'Google Drive/c.txt', name: 'c.txt', mimeType: 'text/plain', size: 0, modifiedTime: 't3' },
  ];
  const fake = fakeDeps({
    items,
    downloads: {
      a: { bytes: Buffer.from('12345'), mimeType: 'text/plain' },
      b: { bytes: Buffer.from('12345'), mimeType: 'text/plain' },
      c: { bytes: Buffer.from('12345'), mimeType: 'text/plain' },
    },
    usage: { used: 0, quota: 8 },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(fake.puts.length, 1, 'only the first file fits');
  const state = core.status(dir, 'user1', Date.now(), 'sub-1');
  assert.equal(state.report.quota.reached, true);
  assert.ok(state.report.skipped.some((skip) => skip.reason === 'quota'));
});

test('a re-run skips unchanged files, converted ones included, and does not upload them again', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  queueRequest(dir, { tokens });
  const item = ITEMS[0];
  const fake = fakeDeps({
    items: [item],
    downloads: { a: { bytes: Buffer.from('docx-bytes'), mimeType: 'application/msword-word' } },
    convert: convertSome,
  });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(fake.puts.length, 1);
  assert.equal(fake.puts[0].key, 'Google Drive/Docs/report.odt');
  // Same file, same metadata: the re-run imports nothing new even though the
  // destination name and size differ from the source.
  queueRequest(dir, { tokens });
  const rerun = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(rerun.status, 'completed');
  assert.equal(fake.puts.length, 1, 'no second upload for an unchanged file');
  const state = core.status(dir, 'user1', Date.now(), 'sub-1');
  assert.equal(state.report.files.skipped, 1);
  assert.equal(state.report.files.copied, 0);
});

test('a re-run skips mail messages already appended and does not duplicate them', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  queueRequest(dir, { tokens });
  const mail = {
    folders: [{ id: 'INBOX', path: 'Google/INBOX' }],
    messages: { INBOX: [{ id: 'm1', raw: Buffer.from('Subject: Hi\r\n\r\nHello\r\n') }] },
  };
  const fake = fakeDeps({ items: [], mail });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(fake.appended.length, 1);
  queueRequest(dir, { tokens });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(fake.appended.length, 1, 'the emailed message is not appended twice');
  assert.equal(core.mapFor(dir, 'user1')['mail:INBOX:m1'].folder, 'Google/INBOX');
});

test('a message under two labels is appended to each label folder once', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  queueRequest(dir, { tokens });
  const raw = Buffer.from('Subject: Shared\r\n\r\nBody\r\n');
  const mail = {
    folders: [
      { id: 'INBOX', path: 'Google/INBOX' },
      { id: 'Label_1', path: 'Google/Work' },
    ],
    messages: { INBOX: [{ id: 'm1', raw }], Label_1: [{ id: 'm1', raw }] },
  };
  const fake = fakeDeps({ items: [], mail });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.deepEqual(fake.appended.map((entry) => entry.folder), ['Google/INBOX', 'Google/Work']);
  queueRequest(dir, { tokens });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(fake.appended.length, 2, 'the re-run appends neither copy again');
});

test('mail pages are processed one at a time and keep the source date on APPEND', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const pages = {
    '': { messages: [{ id: 'm1', raw: Buffer.from('Subject: One\r\n\r\n1\r\n'), date: new Date('2025-05-01T10:00:00Z') }], nextPageToken: 'p2' },
    p2: { messages: [{ id: 'm2', raw: Buffer.from('Subject: Two\r\n\r\n2\r\n') }], nextPageToken: '' },
  };
  const seenTokens = [];
  const fake = fakeDeps({ items: [] });
  fake.deps.providerFactory = () => ({
    driveItems: async () => [],
    driveTree: (list) => list,
    mailFolders: async () => [{ id: 'INBOX', path: 'Google/INBOX' }],
    mailMessages: async (folderId, { pageToken = '' } = {}) => {
      seenTokens.push(pageToken);
      return pages[pageToken];
    },
    calendars: async () => [],
    contacts: async () => [],
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.deepEqual(seenTokens, ['', 'p2']);
  assert.deepEqual(fake.appended.map((entry) => entry.raw.toString().split('\r\n')[0]), ['Subject: One', 'Subject: Two']);
  assert.equal(fake.appended[0].options.date.toISOString(), '2025-05-01T10:00:00.000Z');
  assert.deepEqual(fake.appended[1].options, {});
});

test('a changed file replacing an existing object counts only its size change against the quota', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  const item = { id: 'a', path: 'Google Drive/a.txt', name: 'a.txt', mimeType: 'text/plain', size: 5, modifiedTime: 't1' };
  queueRequest(dir, { tokens });
  const first = fakeDeps({
    items: [item],
    downloads: { a: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } },
    usage: { used: 0, quota: 5 },
  });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: first.deps });
  assert.equal(first.puts.length, 1);
  // The bucket is now full (used 5 of 5). The same-size file changes: replacing
  // it adds nothing, so the pre-check and running cap both allow it.
  queueRequest(dir, { tokens });
  const second = fakeDeps({
    items: [{ ...item, modifiedTime: 't2', size: 5 }],
    downloads: { a: { bytes: Buffer.from('world'), mimeType: 'text/plain' } },
    usage: { used: 5, quota: 5 },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: second.deps });
  assert.equal(result.status, 'completed');
  assert.equal(second.puts.length, 1);
  assert.equal(core.status(dir, 'user1', Date.now(), 'sub-1').report.quota.reached, undefined);
});

test('mail is skipped when the destination only offers a shared login', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  config.imap = { ...config.imap, shared: false, user: 'shared@talos-cloud.local', password: 'shared' };
  queueRequest(dir);
  const fake = fakeDeps({
    items: [],
    mail: { folders: [{ id: 'INBOX', path: 'Google/INBOX' }], messages: { INBOX: [{ id: 'm1', raw: Buffer.from('x') }] } },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(fake.appended.length, 0, 'a shared login must not import member mail');
  assert.ok(
    core
      .status(dir, 'user1', Date.now(), 'sub-1')
      .report.skipped.some((skip) => skip.path === 'mail' && /per-member/.test(skip.reason)),
  );
});

test('a temporary key that cannot be deleted is reported and retried by the next job', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  queueRequest(dir, { tokens });
  const fake = fakeDeps({ items: [] });
  fake.deps.bucketCredentials = async () => ({ accessKeyId: 'ak-stuck', secretAccessKey: 'sk', bucket: 'user-user1' });
  fake.deps.releaseCredentials = async () => false;
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  const report = core.status(dir, 'user1', Date.now(), 'sub-1').report;
  assert.ok(report.skipped.some((skip) => skip.path === 'storage:temp-key'));
  assert.equal(core.mapFor(dir, 'user1')['cleanup:storage:ak-stuck'].accessKeyId, 'ak-stuck');
  // The next job retries the delete and clears the entry.
  queueRequest(dir, { tokens });
  const retried = [];
  const next = fakeDeps({ items: [] });
  next.deps.bucketCredentials = async () => ({ accessKeyId: 'ak-new', secretAccessKey: 'sk', bucket: 'user-user1' });
  next.deps.releaseCredentials = async (slug, key, requestOverride) => {
    retried.push({ slug, key, requestOverride });
    return true;
  };
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: next.deps });
  assert.ok(retried.some((entry) => entry.key === 'ak-stuck' && entry.requestOverride?.capability !== undefined));
  assert.equal(core.mapFor(dir, 'user1')['cleanup:storage:ak-stuck'], undefined);
});

test('a cleanup-pending job keeps its capability valid until the retry succeeds', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  queueRequest(dir, { tokens, capabilityKey: 'cap-key' });
  const failing = fakeDeps({ items: [] });
  failing.deps.releaseCredentials = async () => false;
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: failing.deps });
  assert.equal(failing.revokedCapabilities.length, 0, 'the capability stays valid for the retry');
  queueRequest(dir, { tokens, capabilityKey: 'cap-key' });
  const ok = fakeDeps({ items: [] });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: ok.deps });
  assert.ok(ok.revokedCapabilities.length >= 1, 'the saved and the new capability are revoked');
});

test('stale job app passwords are swept before a new one is minted', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const order = [];
  const fake = fakeDeps({ items: [] });
  fake.deps.revokeJobTokens = async (args) => {
    order.push(`sweep:${args.uid}`);
    return { revoked: 1 };
  };
  fake.deps.mintAppPassword = async (args) => {
    order.push(`mint:${args.name}`);
    return { token: 'app-token' };
  };
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(order[0], 'sweep:user1@talos-cloud.local');
  assert.match(order[1], /^mint:talos-import-[0-9a-f]{24}-[0-9a-f]{8}$/);
});

test('plaintext mail needs the local-inbox flag as well as the dev hostname', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  config.imap = { host: 'smtp4dev', port: 1143, secure: false, user: '', password: '', shared: false };
  queueRequest(dir);
  const fake = fakeDeps({
    items: [],
    mail: { folders: [{ id: 'INBOX', path: 'Google/INBOX' }], messages: { INBOX: [{ id: 'm1', raw: Buffer.from('x') }] } },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(fake.appended.length, 0);
  assert.ok(
    core
      .status(dir, 'user1', Date.now(), 'sub-1')
      .report.skipped.some((skip) => skip.path === 'mail' && /TLS is required/.test(skip.reason)),
  );
});

test('a cancelled account stops the job between files', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({
    items: [
      { id: 'a', path: 'Google Drive/a.txt', name: 'a.txt', mimeType: 'text/plain', size: 1, modifiedTime: 't1' },
      { id: 'b', path: 'Google Drive/b.txt', name: 'b.txt', mimeType: 'text/plain', size: 1, modifiedTime: 't2' },
    ],
    downloads: {
      a: { bytes: Buffer.from('a'), mimeType: 'text/plain' },
      b: { bytes: Buffer.from('b'), mimeType: 'text/plain' },
    },
  });
  const makeClient = fake.deps.s3For;
  fake.deps.s3For = () => {
    const client = makeClient();
    return {
      ...client,
      put: async (key, body, mime) => {
        const result = await client.put(key, body, mime);
        core.markCancelled(dir, 'user1');
        return result;
      },
    };
  };
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'failed');
  assert.equal(result.cancelled, true);
  assert.equal(fake.puts.length, 1, 'the second file is not copied after the cancellation');
  assert.match(core.status(dir, 'user1', Date.now(), 'sub-1').error, /cancelled/);
});

test('an existing object at the planned destination is preserved and the import is renamed', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({
    items: [
      { id: 'a', path: 'Google Drive/note.txt', name: 'note.txt', mimeType: 'text/plain', size: 3, modifiedTime: 't1' },
    ],
    downloads: { a: { bytes: Buffer.from('new'), mimeType: 'text/plain' } },
  });
  // The member already has a file at that path (no matching ETag).
  fake.deps.objectExists = async (slug, key) => ({ exists: key === 'Google Drive/note.txt', etag: 'member-etag' });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(fake.puts.length, 1);
  assert.notEqual(fake.puts[0].key, 'Google Drive/note.txt', 'the existing object is not overwritten');
  assert.equal(fake.puts[0].key, 'Google Drive/note (a).txt');
});

test('a changed source replaces only the exact object this map recorded', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  const item = { id: 'a', path: 'Google Drive/a.txt', name: 'a.txt', mimeType: 'text/plain', size: 1, modifiedTime: 't1' };
  queueRequest(dir, { tokens });
  // First import records the ETag the put answered.
  const first = fakeDeps({ items: [item], downloads: { a: { bytes: Buffer.from('v1'), mimeType: 'text/plain' } } });
  first.deps.s3For = () => ({
    put: async (key) => {
      first.puts.push({ key });
      return { answer: { ok: true, headers: { get: (name) => (name === 'etag' ? '"etag-1"' : null) } } };
    },
    delete: async () => ({ answer: { ok: true } }),
  });
  first.deps.objectExists = async () => ({ exists: false, etag: '' });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: first.deps });
  const stored = core.mapFor(dir, 'user1').a;
  assert.equal(stored.etag, '"etag-1"');
  // Source changes; the probe reports our exact object's ETag: replacement allowed.
  queueRequest(dir, { tokens });
  const second = fakeDeps({
    items: [{ ...item, modifiedTime: 't2', size: 2 }],
    downloads: { a: { bytes: Buffer.from('v2'), mimeType: 'text/plain' } },
  });
  second.deps.objectExists = async (slug, key) => ({
    exists: key === stored.path,
    etag: key === stored.path ? stored.etag : '',
  });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: second.deps });
  assert.equal(second.puts.length, 1);
  assert.equal(second.puts[0].key, stored.path, 'our own unchanged object may be replaced');
});

test('a capability that could not be revoked is kept and retried by the next job', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  queueRequest(dir, { tokens, capabilityKey: 'cap-key' });
  const failing = fakeDeps({ items: [] });
  failing.deps.revokeCapability = async () => false;
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: failing.deps });
  const pending = core.mapFor(dir, 'user1');
  const entry = Object.entries(pending).find(([key]) => key.startsWith('cleanup:capability:'));
  assert.ok(entry, 'the capability is kept for the retry');
  queueRequest(dir, { tokens, capabilityKey: 'cap-key' });
  const retried = [];
  const ok = fakeDeps({ items: [] });
  ok.deps.revokeCapability = async (slug, requestId, capability) => {
    retried.push(capability);
    return true;
  };
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: ok.deps });
  assert.ok(retried.includes(entry[1].capability), 'the pending capability is retried');
  const after = core.mapFor(dir, 'user1');
  assert.equal(Object.keys(after).some((key) => key.startsWith('cleanup:capability:')), false);
});

test('shared mailbox mode is refused on a real IMAP host', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  config.imap = { host: 'imap.example.org', port: 993, secure: true, user: 'shared', password: 'x', shared: true };
  queueRequest(dir);
  const fake = fakeDeps({
    items: [],
    mail: { folders: [{ id: 'INBOX', path: 'Google/INBOX' }], messages: { INBOX: [{ id: 'm1', raw: Buffer.from('x') }] } },
  });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(fake.appended.length, 0);
  assert.ok(
    core
      .status(dir, 'user1', Date.now(), 'sub-1')
      .report.skipped.some((skip) => /shared mailbox login/.test(skip.reason)),
  );
});

test('the storage capability is revoked at the end of the job', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir, { capabilityKey: 'cap-key' });
  const fake = fakeDeps({ items: [] });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(fake.revokedCapabilities.length, 1);
  assert.equal(fake.revokedCapabilities[0].slug, 'user1');
  assert.match(fake.revokedCapabilities[0].capability, /^\d+\.[0-9a-f]{64}$/);
});

test('a download that exceeds the per-file cap is aborted and reported', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({ items: [] });
  fake.deps.providerFactory = () => ({
    driveItems: async () => [
      { id: 'big', path: 'Google Drive/big.bin', name: 'big.bin', mimeType: 'application/octet-stream', size: 0, modifiedTime: 't' },
    ],
    driveTree: (list) => list,
    download: async () => {
      throw new Error('file too large');
    },
    mailFolders: async () => [],
    calendars: async () => [],
    contacts: async () => [],
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(fake.puts.length, 0);
  assert.ok(
    core.status(dir, 'user1', Date.now(), 'sub-1').report.skipped.some(
      (skip) => skip.path === 'Google Drive/big.bin' && skip.reason === 'file too large',
    ),
  );
});

test('a renamed file deletes its old object and earns no replacement credit', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  const first = { id: 'a', path: 'Google Drive/a.txt', name: 'a.txt', mimeType: 'text/plain', size: 5, modifiedTime: 't1' };
  queueRequest(dir, { tokens });
  const one = fakeDeps({ items: [first], downloads: { a: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } } });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: one.deps });
  queueRequest(dir, { tokens });
  const moved = { ...first, path: 'Google Drive/renamed.txt', name: 'renamed.txt' };
  const two = fakeDeps({
    items: [moved],
    downloads: { a: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } },
    usage: { used: 5, quota: 5 },
  });
  two.deps.objectExists = async (slug, key) => ({ exists: key === 'Google Drive/a.txt', etag: '"etag-1"' });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: two.deps });
  assert.equal(result.status, 'failed', 'renaming to a full drive needs space for the new copy');
  assert.match(core.status(dir, 'user1', Date.now(), 'sub-1').error, /does not fit/);
  queueRequest(dir, { tokens });
  const three = fakeDeps({
    items: [moved],
    downloads: { a: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } },
    usage: { used: 5, quota: 20 },
  });
  three.deps.objectExists = async (slug, key) => ({ exists: key === 'Google Drive/a.txt', etag: '"etag-1"' });
  const done = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: three.deps });
  assert.equal(done.status, 'completed');
  assert.deepEqual(three.puts.map((put) => put.key), ['Google Drive/renamed.txt']);
  assert.deepEqual(three.deletes, ['Google Drive/a.txt']);
});

test('an old object that cannot be deleted keeps the map on the old path for a retry', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  const first = { id: 'a', path: 'Google Drive/a.txt', name: 'a.txt', mimeType: 'text/plain', size: 5, modifiedTime: 't1' };
  queueRequest(dir, { tokens });
  const one = fakeDeps({ items: [first], downloads: { a: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } } });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: one.deps });
  queueRequest(dir, { tokens });
  const moved = { ...first, path: 'Google Drive/moved.txt', name: 'moved.txt' };
  const failing = fakeDeps({
    items: [moved],
    downloads: { a: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } },
  });
  failing.deps.objectExists = async (slug, key) => ({ exists: key === 'Google Drive/a.txt', etag: '"etag-1"' });
  failing.deps.s3For = () => ({
    put: async (key) => { failing.puts.push({ key }); return { answer: { ok: true } }; },
    delete: async () => ({ answer: { ok: false, status: 500 } }),
  });
  const firstRun = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: failing.deps });
  assert.equal(firstRun.status, 'completed');
  const afterFirst = core.mapFor(dir, 'user1');
  assert.equal(afterFirst.a.path, 'Google Drive/moved.txt', 'the landed object is recorded');
  assert.equal(afterFirst['cleanup:old:Google Drive/a.txt'].path, 'Google Drive/a.txt', 'the old path is tracked for cleanup');
  queueRequest(dir, { tokens });
  const retry = fakeDeps({
    items: [moved],
    downloads: { a: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } },
  });
  retry.deps.objectExists = async (slug, key) => ({ exists: key === 'Google Drive/a.txt', etag: '"etag-1"' });
  const second = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: retry.deps });
  assert.equal(second.status, 'completed');
  assert.equal(retry.puts.length, 0, 'the unchanged new object is not uploaded again');
  assert.deepEqual(retry.deletes, ['Google Drive/a.txt']);
  assert.equal(core.mapFor(dir, 'user1')['cleanup:old:Google Drive/a.txt'], undefined);
});

test('two files converting to the same name land on distinct paths', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({
    items: [
      { id: 'aaaa1111', path: 'Google Drive/Plan.docx', name: 'Plan.docx', mimeType: 'application/msword-word', size: 1, modifiedTime: 't1' },
      { id: 'bbbb2222', path: 'Google Drive/Plan.odt', name: 'Plan.odt', mimeType: 'application/vnd.oasis.opendocument.text', size: 1, modifiedTime: 't2' },
    ],
    downloads: {
      aaaa1111: { bytes: Buffer.from('docx'), mimeType: 'application/msword-word' },
      bbbb2222: { bytes: Buffer.from('odt'), mimeType: 'application/vnd.oasis.opendocument.text' },
    },
    convert: convertSome,
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  const keys = fake.puts.map((put) => put.key).sort();
  assert.equal(new Set(keys).size, 2, 'neither converted file overwrites the other');
  assert.ok(keys.includes('Google Drive/Plan.odt'));
  assert.ok(keys.some((key) => /Plan \(bbbb2222\)\.odt$/.test(key)));
});

test('a shrinking replacement offsets a new file when the drive is full', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  const item = { id: 'a', path: 'Google Drive/a.txt', name: 'a.txt', mimeType: 'text/plain', size: 10, modifiedTime: 't1' };
  queueRequest(dir, { tokens });
  const first = fakeDeps({
    items: [item],
    downloads: { a: { bytes: Buffer.from('0123456789'), mimeType: 'text/plain' } },
    usage: { used: 0, quota: 10 },
  });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: first.deps });
  queueRequest(dir, { tokens });
  const second = fakeDeps({
    items: [
      { ...item, size: 5, modifiedTime: 't2' },
      { id: 'b', path: 'Google Drive/b.txt', name: 'b.txt', mimeType: 'text/plain', size: 5, modifiedTime: 't3' },
    ],
    downloads: {
      a: { bytes: Buffer.from('12345'), mimeType: 'text/plain' },
      b: { bytes: Buffer.from('67890'), mimeType: 'text/plain' },
    },
    usage: { used: 10, quota: 10 },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: second.deps });
  assert.equal(result.status, 'completed');
  assert.deepEqual(second.puts.map((put) => put.key), ['Google Drive/a.txt', 'Google Drive/b.txt']);
});

test('a crashed job is resumed by a stale claim while its sealed token is still on disk', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const request = core.currentRequest(dir, 'user1');
  assert.ok(request.sealedTokens, 'the token is sealed on the request before the run');
  assert.ok(core.claim(dir, request, 'worker-crashed', Date.now() - 2 * core.STALE_MS));
  const fake = fakeDeps({ items: [] });
  const result = await processJob({ config, request, deps: fake.deps });
  assert.equal(result.status, 'completed');
  const stored = JSON.parse(fs.readFileSync(core.requestPath(dir, 'user1', request.requestId), 'utf8'));
  assert.equal(stored.sealedTokens, undefined, 'the token is erased only once the job is terminal');
});

test('a file above the per-file limit is skipped and reported, not buffered', async () => {
  const dir = scratch();
  const config = baseConfig(dir, { maxFileBytes: 4 });
  queueRequest(dir);
  const fake = fakeDeps({
    items: [
      { id: 'small', path: 'Google Drive/s.txt', name: 's.txt', mimeType: 'text/plain', size: 2, modifiedTime: 't1' },
      { id: 'big', path: 'Google Drive/b.txt', name: 'b.txt', mimeType: 'text/plain', size: 50, modifiedTime: 't2' },
      { id: 'sneaky', path: 'Google Drive/n.txt', name: 'n.txt', mimeType: 'text/plain', size: 0, modifiedTime: 't3' },
    ],
    downloads: {
      small: { bytes: Buffer.from('hi'), mimeType: 'text/plain' },
      sneaky: { bytes: Buffer.from('123456'), mimeType: 'text/plain' },
    },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.deepEqual(fake.puts.map((put) => put.key), ['Google Drive/s.txt']);
  const report = core.status(dir, 'user1', Date.now(), 'sub-1').report;
  const large = report.skipped.filter((skip) => skip.reason === 'file too large').map((skip) => skip.path);
  assert.deepEqual(large.sort(), ['Google Drive/b.txt', 'Google Drive/n.txt']);
});

test('files already imported unchanged do not count against the quota pre-check', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  const tokens = { accessToken: 'at', refreshToken: 'rt', expiresAt: Date.now() + 3600_000, scope: 'read' };
  const items = [ITEMS[1]];
  const downloads = { b: { bytes: Buffer.from('hello'), mimeType: 'text/plain' } };
  queueRequest(dir, { tokens });
  const first = fakeDeps({ items, downloads, usage: { used: 0, quota: 100 } });
  await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: first.deps });
  assert.equal(first.puts.length, 1);
  // The drive now holds the file: used=5, quota=10 leaves 5, while the source
  // reports 5 — a re-run with nothing new to copy must still be accepted.
  queueRequest(dir, { tokens });
  const rerun = fakeDeps({ items, downloads, usage: { used: 5, quota: 10 } });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: rerun.deps });
  assert.equal(result.status, 'completed');
  assert.equal(rerun.puts.length, 0);
  // One more new file of 6 bytes does not fit the 5 remaining.
  queueRequest(dir, { tokens });
  const bigger = fakeDeps({
    items: [...items, { id: 'n', path: 'Google Drive/new.txt', name: 'new.txt', mimeType: 'text/plain', size: 6, modifiedTime: 't9' }],
    downloads: { n: { bytes: Buffer.from('123456'), mimeType: 'text/plain' } },
    usage: { used: 5, quota: 10 },
  });
  const refused = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: bigger.deps });
  assert.equal(refused.status, 'failed');
  assert.match(core.status(dir, 'user1', Date.now(), 'sub-1').error, /does not fit/);
});

test('a second worker cannot run a request that is already claimed', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const request = core.currentRequest(dir, 'user1');
  assert.ok(core.claim(dir, request, 'other-worker', Date.now()));
  const fake = fakeDeps({ items: [] });
  const result = await processJob({ config, request, deps: fake.deps });
  assert.equal(result.skipped, true);
});

test('an expired access token is refreshed before the job runs', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir, { tokens: { accessToken: 'old', refreshToken: 'rt', expiresAt: Date.now() + 1000, scope: 'read' } });
  let seenToken = '';
  const fake = fakeDeps({ items: [], refreshAnswer: { access_token: 'fresh', expires_in: 3600 } });
  fake.deps.providerFactory = (alias, options) => {
    seenToken = options.accessToken;
    return {
      driveItems: async () => [],
      driveTree: (list) => list,
      mailFolders: async () => [],
      calendars: async () => [],
      contacts: async () => [],
    };
  };
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(seenToken, 'fresh');
});

test('a missing provider configuration fails the job and discards the token', async () => {
  const dir = scratch();
  const config = baseConfig(dir, { clients: {} });
  const q = queueRequest(dir);
  const fake = fakeDeps({});
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'failed');
  assert.match(core.status(dir, 'user1', Date.now(), 'sub-1').error, /not configured/);
  assert.equal(JSON.parse(fs.readFileSync(core.requestPath(dir, 'user1', q.requestId), 'utf8')).sealedTokens, undefined);
});

test('pollOnce drains the next pending request and reports nothing left', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({ items: [] });
  const first = await pollOnce({ config, deps: fake.deps });
  assert.equal(first.processed, 1);
  const second = await pollOnce({ config, deps: fake.deps });
  assert.equal(second.processed, 0);
});

test('the report and the notification text name what happened', () => {
  const report = reportOf({ provider: 'microsoft' }, {
    files: { total: 1, copied: 1, skipped: 0, converted: 1, failed: 0, bytes: 10 },
    mail: { folders: 1, messages: 2 },
    calendar: { events: 3 },
    contacts: { count: 4 },
    conversionFailures: [{ path: 'a.docx', reason: 'x' }],
    skipped: [{ path: 'b', reason: 'quota' }],
    quota: { limit: 10, used: 0, remaining: 10 },
  });
  assert.equal(report.provider, 'microsoft');
  const text = notificationText({ provider: 'microsoft' }, {
    files: report.files,
    mail: report.mail,
    calendar: report.calendar,
    contacts: report.contacts,
    conversionFailures: report.conversionFailures,
    skipped: report.skipped,
  });
  assert.match(text, /Files copied: 1/);
  assert.match(text, /a\.docx: x/);
  assert.match(text, /b: quota/);
});

test('the temporary storage key is minted and deleted through the storage service', async () => {
  const config = baseConfig(scratch(), { storageUrl: 'http://storage', storageToken: 'tok' });
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push({ url, init });
    if (init.method === 'POST') {
      return {
        ok: true,
        status: 201,
        json: async () => ({ accessKeyId: 'ak-import', secretAccessKey: 'sk-import', bucket: `${NS}-default` }),
      };
    }
    return { ok: true, status: 204, json: async () => ({}) };
  };
  const request = { requestId: 'abcdef0123456789abcdef01', capability: 'cap-value' };
  const creds = await mintBucketCredentials({ namespace: NS, request, config, fetchImpl });
  assert.deepEqual(creds, { accessKeyId: 'ak-import', secretAccessKey: 'sk-import', bucket: `${NS}-default` });
  assert.equal(calls[0].url, `http://storage/accounts/${NS}/import-credential`);
  assert.equal(calls[0].init.headers.authorization, 'Bearer tok');
  const body = JSON.parse(calls[0].init.body);
  assert.match(body.name, /^import-abcdef0123456789abcdef01-[0-9a-f]{8}$/, 'the key name carries the job id');
  assert.equal(body.requestId, 'abcdef0123456789abcdef01');
  assert.equal(body.capability, 'cap-value');
  assert.equal(
    await releaseBucketCredentials({ namespace: NS, request, accessKeyId: 'ak-import', config, fetchImpl }),
    true,
  );
  assert.equal(calls[1].init.method, 'DELETE');
  assert.equal(calls[1].url, `http://storage/accounts/${NS}/credentials/ak-import`);
  assert.equal(calls[1].init.headers['x-import-request'], 'abcdef0123456789abcdef01');
  assert.equal(calls[1].init.headers['x-import-capability'], 'cap-value');
  await assert.rejects(
    () => mintBucketCredentials({ namespace: NS, config: baseConfig(scratch()), fetchImpl }),
    /not configured/,
  );
  await assert.rejects(() => mintBucketCredentials({ namespace: 'Bad Slug', config, fetchImpl }), /invalid namespace/);
});

test('bucket usage reads Garage quota objects and the default bucket label', async () => {
  const config = baseConfig(scratch(), { storageUrl: 'http://storage', storageToken: 'tok' });
  let seenHeaders = null;
  const fetchImpl = async (url, init = {}) => {
    seenHeaders = init.headers;
    return {
      ok: true,
      status: 200,
      json: async () => ({
        buckets: [
          { label: 'photos', name: `${NS}-photos`, bytes: 1, quota: null },
          { label: 'default', name: `${NS}-default`, bytes: 42, quota: { maxSize: 100, maxObjects: null } },
        ],
      }),
    };
  };
  const request = { requestId: 'abcdef0123456789abcdef01', capability: 'cap' };
  assert.deepEqual(await readBucketUsage({ namespace: NS, request, config, fetchImpl }), { used: 42, quota: 100 });
  assert.equal(seenHeaders['x-import-request'], request.requestId);
  assert.equal(seenHeaders['x-import-capability'], 'cap');
  assert.deepEqual(await readBucketUsage({ namespace: NS, config: baseConfig(scratch()), fetchImpl }), {
    used: 0,
    quota: 10 * 1024 ** 3,
  });
  const noQuota = async () => ({
    ok: true,
    status: 200,
    json: async () => ({ buckets: [{ label: 'default', name: `${NS}-default`, bytes: 7, quota: null }] }),
  });
  assert.deepEqual(await readBucketUsage({ namespace: NS, config, fetchImpl: noQuota }), {
    used: 7,
    quota: 10 * 1024 ** 3,
  });
});

test('a destination path from provider data can never escape the drive', () => {
  assert.equal(safeDestinationPath('Google Drive/a/b.txt'), 'Google Drive/a/b.txt');
  assert.equal(safeDestinationPath('Google Drive/../secret'), null);
  assert.equal(safeDestinationPath('/etc/passwd'), null);
  assert.equal(safeDestinationPath('Google Drive//a.txt'), null);
  assert.equal(safeDestinationPath('Google Drive/a\\b.txt'), null);
  assert.equal(safeDestinationPath(''), null);
});

test('a failed app-password revoke and a missing default calendar are reported', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({
    items: [],
    calendars: [{ id: 'cal', name: 'Primary', events: ['BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n'] }],
    contacts: [],
  });
  fake.deps.revokeAppPassword = async (args) => {
    fake.revoked.push(args);
    return { revoked: false };
  };
  fake.deps.nextcloudFor = () => ({
    defaultCalendar: async () => null,
    defaultAddressBook: async () => null,
    putEvent: async () => {},
    putContact: async () => {},
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  const state = core.status(dir, 'user1', Date.now(), 'sub-1');
  const reasons = state.report.skipped.map((skip) => `${skip.path}:${skip.reason}`);
  assert.ok(reasons.includes('calendar:no default calendar'));
  assert.ok(reasons.includes('contacts:no default address book'));
  assert.ok(reasons.includes('nextcloud:app-password:revoke failed'));
});

test('an unsafe destination path from the provider is skipped, not written', async () => {
  const dir = scratch();
  const config = baseConfig(dir);
  queueRequest(dir);
  const fake = fakeDeps({
    items: [{ id: 'x', path: 'Google Drive/../escape.txt', name: 'escape.txt', mimeType: 'text/plain', size: 1, modifiedTime: 't' }],
    downloads: { x: { bytes: Buffer.from('x'), mimeType: 'text/plain' } },
  });
  const result = await processJob({ config, request: core.currentRequest(dir, 'user1'), deps: fake.deps });
  assert.equal(result.status, 'completed');
  assert.equal(fake.puts.length, 0);
  assert.ok(core.status(dir, 'user1', Date.now(), 'sub-1').report.skipped.some((skip) => skip.reason === 'unsafe path'));
});

test('configuration comes from the environment with safe defaults', () => {
  const config = configFromEnv({
    IMPORT_DIR: '/data/import',
    IMPORT_KEY: 'k',
    IMPORT_CLIENTS: JSON.stringify({ google: { clientId: 'g', clientSecret: 's' } }),
  });
  assert.equal(config.dir, '/data/import');
  assert.equal(config.port, 8093);
  assert.deepEqual(Object.keys(config.clients), ['google']);
  assert.equal(config.imap.host, '');
  assert.equal(config.quotaDefault, 10 * 1024 ** 3);
});
