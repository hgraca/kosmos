// The portal's side of an account removal: the confirmation phrase, the request
// it leaves on the volume shared with the seeder, and the state it reports back.
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const {
  DELETION_PHRASE,
  DELETION_DELAY_SECONDS,
  confirmationAccepted,
  deletionKey,
  requestDeletion,
  deletionStatus,
  deletionProtected,
  deletionTokenOwners,
  deletionDeclaredAccounts,
} = require('../deletion');

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-deletion-'));
}

function files(dir) {
  return fs.readdirSync(dir).filter((name) => name.endsWith('.json')).sort();
}

function readRecord(dir) {
  const [file] = files(dir);
  return JSON.parse(fs.readFileSync(path.join(dir, file), 'utf8'));
}

const NOW = 1_700_000_000_000;
const SUB = '0193a5c4-7b1e-7c2a-8f00-1234567890ab';
const hash = (value) => crypto.createHash('sha256').update(value).digest('hex');

test('the confirmation is the exact phrase, trimmed', () => {
  assert.equal(DELETION_PHRASE, 'delete my account');
  assert.equal(confirmationAccepted('delete my account'), true);
  assert.equal(confirmationAccepted('  delete my account\n'), true);
  assert.equal(confirmationAccepted('Delete my account'), false);
  assert.equal(confirmationAccepted('delete my account please'), false);
  assert.equal(confirmationAccepted(''), false);
  assert.equal(confirmationAccepted(undefined), false);
});

test('a deletion request is due 24 hours after it is made', () => {
  const dir = scratch();
  const result = requestDeletion(
    dir,
    { login: 'ada.lovelace@talos-cloud.local', slug: 'ada-lovelace', sub: SUB },
    NOW,
  );
  const due = Math.floor(NOW / 1000) + DELETION_DELAY_SECONDS;
  assert.equal(DELETION_DELAY_SECONDS, 24 * 60 * 60);
  assert.deepEqual(result, { dueAt: due, created: true });
  const names = files(dir);
  assert.equal(names.length, 1);
  assert.equal(names[0], `${deletionKey('ada-lovelace')}.pending.json`);
  const record = readRecord(dir);
  assert.equal(record.login, 'ada.lovelace@talos-cloud.local');
  assert.equal(record.slug, 'ada-lovelace');
  assert.equal(record.slugHash, deletionKey('ada-lovelace'));
  assert.equal(record.loginHash, hash('ada.lovelace@talos-cloud.local'));
  assert.equal(record.status, 'pending');
  assert.equal(record.dueAt, due);
  assert.equal(record.requestedAt, Math.floor(NOW / 1000));
  assert.ok(record.emailHashes.includes(hash('ada.lovelace@talos-cloud.local')));
});

test('a request file name carries the hashed slug, never the plain slug', () => {
  const dir = scratch();
  requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  const names = files(dir);
  assert.equal(names.length, 1);
  assert.equal(names[0], `${deletionKey('ada')}.pending.json`);
  assert.equal(deletionKey('ada'), hash('ada'));
  assert.equal(names[0].includes('ada'), false);
  assert.equal(names[0].endsWith('.json'), true);
});

test('a request records the Keycloak subject the session named', () => {
  const dir = scratch();
  const sub = '0193A5C4-7B1E-7C2A-8F00-1234567890AB';
  requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub }, NOW);
  const record = readRecord(dir);
  assert.equal(record.sub, sub.toLowerCase());
  assert.equal(record.login, 'ada@talos-cloud.local');
});

test('a request without a valid Keycloak subject is refused', () => {
  const dir = scratch();
  for (const sub of ['', 'not-a-uuid', undefined]) {
    assert.deepEqual(
      requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub }, NOW),
      { error: 'invalid' },
      String(sub),
    );
  }
  assert.deepEqual(fs.readdirSync(dir), []);
});

test('a deletion request records hashes of the addresses known when scheduled', () => {
  const dir = scratch();
  requestDeletion(
    dir,
    {
      login: 'ada@talos-cloud.local',
      slug: 'ada',
      sub: SUB,
      emails: ['Ada@Talos-Cloud.local', 'recovery@example.com', 'recovery@example.com', ''],
    },
    NOW,
  );
  const record = readRecord(dir);
  assert.deepEqual(record.emailHashes, [
    hash('ada@talos-cloud.local'),
    hash('recovery@example.com'),
  ]);
});

test('a second request keeps the first schedule rather than extending the wait', () => {
  const dir = scratch();
  const first = requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  const second = requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW + 60_000);
  assert.equal(first.created, true);
  assert.equal(second.created, false);
  assert.equal(second.dueAt, first.dueAt);
  assert.equal(files(dir).length, 1);
});

test('a published request leaves no temporary file behind', () => {
  const dir = scratch();
  requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  assert.equal(files(dir).length, 1);
  assert.deepEqual(
    fs.readdirSync(dir).filter((name) => name.includes('.tmp')),
    [],
  );
});

test('a deleted tombstone is kept when a new request replaces it', () => {
  const dir = scratch();
  requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  const oldFile = path.join(dir, files(dir)[0]);
  const record = JSON.parse(fs.readFileSync(oldFile, 'utf8'));
  const tombstone = path.join(dir, `${deletionKey('ada')}.deadbeefdeadbeef.json`);
  fs.writeFileSync(
    tombstone,
    JSON.stringify({
      status: 'deleted',
      deletedAt: 1,
      slugHash: record.slugHash,
      loginHash: record.loginHash,
      emailHashes: record.emailHashes,
    }),
  );
  fs.unlinkSync(oldFile);
  const again = requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW + 86_400_000);
  assert.equal(again.created, true);
  assert.equal(again.dueAt, Math.floor((NOW + 86_400_000) / 1000) + DELETION_DELAY_SECONDS);
  assert.equal(files(dir).length, 2);
  assert.equal(JSON.parse(fs.readFileSync(tombstone, 'utf8')).status, 'deleted');
  const pending = path.join(dir, `${deletionKey('ada')}.pending.json`);
  assert.equal(JSON.parse(fs.readFileSync(pending, 'utf8')).status, 'pending');
});

test('the status reports a pending request and a refused one', () => {
  const dir = scratch();
  assert.equal(deletionStatus(dir, 'ada'), null);
  requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  assert.deepEqual(deletionStatus(dir, 'ada'), {
    status: 'pending',
    dueAt: Math.floor(NOW / 1000) + DELETION_DELAY_SECONDS,
  });
  const file = path.join(dir, files(dir)[0]);
  const record = JSON.parse(fs.readFileSync(file, 'utf8'));
  fs.writeFileSync(file, JSON.stringify({ ...record, status: 'failed', reason: 'token-owner' }));
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'failed', reason: 'token-owner' });
  fs.writeFileSync(file, JSON.stringify({ ...record, status: 'deleted' }));
  assert.equal(deletionStatus(dir, 'ada'), null);
  fs.writeFileSync(file, 'not json');
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'unreadable' });
});

test('an unreadable matching record is reported as unreadable', () => {
  const dir = scratch();
  fs.writeFileSync(path.join(dir, `${deletionKey('ada')}.deadbeefdeadbeef.json`), 'not json');
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'unreadable' });
  fs.writeFileSync(
    path.join(dir, `${deletionKey('ada')}.deadbeefdeadbeef.json`),
    JSON.stringify({ status: 'pending', dueAt: 1 }),
  );
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'unreadable' });
  fs.writeFileSync(
    path.join(dir, `${deletionKey('ada')}.deadbeefdeadbeef.json`),
    JSON.stringify({ status: 'mystery', slugHash: deletionKey('ada') }),
  );
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'unreadable' });
  assert.equal(deletionProtected(dir, 'ada'), true);
});

test('a protected manual record blocks self-service deletion', () => {
  const dir = scratch();
  const slugHash = deletionKey('ada');
  assert.equal(deletionProtected(dir, 'ada'), false);
  fs.writeFileSync(
    path.join(dir, `${slugHash}.deadbeefdeadbeef.json`),
    JSON.stringify({ status: 'protected', slugHash }),
  );
  assert.equal(deletionProtected(dir, 'ada'), true);
});

test('a failed request can be replaced by a new one', () => {
  const dir = scratch();
  requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  const file = path.join(dir, files(dir)[0]);
  const record = JSON.parse(fs.readFileSync(file, 'utf8'));
  fs.writeFileSync(file, JSON.stringify({ ...record, status: 'failed', reason: 'token-owner' }));
  const again = requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW + 60_000);
  assert.equal(again.created, true);
  assert.equal(again.dueAt, Math.floor((NOW + 60_000) / 1000) + DELETION_DELAY_SECONDS);
  assert.equal(files(dir).length, 1);
  assert.equal(deletionStatus(dir, 'ada').status, 'pending');
});

test('the seeder publishes the cached token owners next to the requests', () => {
  const dir = scratch();
  assert.deepEqual(deletionTokenOwners(dir), []);
  fs.writeFileSync(path.join(dir, '.token-owner'), 'talos-cloud-admin\nold-admin\n');
  assert.deepEqual(deletionTokenOwners(dir), ['talos-cloud-admin', 'old-admin']);
  fs.writeFileSync(path.join(dir, '.token-owner'), '../bad\ntalos-cloud-admin\n');
  assert.deepEqual(deletionTokenOwners(dir), ['talos-cloud-admin']);
});

test('the seeder publishes the realm-declared accounts next to the requests', () => {
  const dir = scratch();
  assert.throws(() => deletionDeclaredAccounts(dir), /ENOENT/);
  fs.writeFileSync(path.join(dir, '.declared'), 'user1@talos-cloud.local\nuser2@talos-cloud.local\n');
  assert.deepEqual(deletionDeclaredAccounts(dir), ['user1@talos-cloud.local', 'user2@talos-cloud.local']);
  fs.writeFileSync(path.join(dir, '.declared'), '\nbad line\nuser1@talos-cloud.local\n');
  assert.deepEqual(deletionDeclaredAccounts(dir), ['user1@talos-cloud.local']);
  fs.rmSync(path.join(dir, '.declared'));
  fs.mkdirSync(path.join(dir, '.declared'));
  assert.throws(() => deletionDeclaredAccounts(dir), /EISDIR/);
});

test('a legacy plain-name pending request is still honoured', () => {
  const dir = scratch();
  const due = Math.floor(NOW / 1000) + DELETION_DELAY_SECONDS;
  const legacy = {
    login: 'ada@talos-cloud.local',
    slug: 'ada',
    sub: SUB,
    status: 'pending',
    requestedAt: Math.floor(NOW / 1000),
    dueAt: due,
    emailHashes: [],
  };
  fs.writeFileSync(path.join(dir, 'ada.json'), JSON.stringify(legacy));
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'pending', dueAt: due });
  assert.deepEqual(
    requestDeletion(
      dir,
      { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB, emails: ['recovery@example.com'] },
      NOW + 1000,
    ),
    { dueAt: due, created: false },
  );
  assert.deepEqual(files(dir), ['ada.json']);
  const unchanged = JSON.parse(fs.readFileSync(path.join(dir, 'ada.json'), 'utf8'));
  assert.deepEqual(unchanged, legacy);
});

test('a legacy plain-name deleted tombstone no longer blocks a new request', () => {
  const dir = scratch();
  const legacy = {
    login: 'ada@talos-cloud.local',
    slug: 'ada',
    sub: SUB,
    status: 'deleted',
    deletedAt: 1,
  };
  fs.writeFileSync(path.join(dir, 'ada.json'), JSON.stringify(legacy));
  assert.equal(deletionStatus(dir, 'ada'), null);
  const again = requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  assert.equal(again.created, true);
  assert.equal(files(dir).length, 2);
  assert.equal(files(dir).includes('ada.json'), true);
});

test('a legacy plain-name failed request is reported and replaceable', () => {
  const dir = scratch();
  fs.writeFileSync(
    path.join(dir, 'ada.json'),
    JSON.stringify({ login: 'ada@talos-cloud.local', slug: 'ada', status: 'failed', reason: 'declared' }),
  );
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'failed', reason: 'declared' });
  const again = requestDeletion(dir, { login: 'ada@talos-cloud.local', slug: 'ada', sub: SUB }, NOW);
  assert.equal(again.created, true);
  assert.equal(deletionStatus(dir, 'ada').status, 'pending');
});

test('a malformed account is refused, never turned into a path', () => {
  const dir = scratch();
  for (const slug of [
    '',
    '../escape',
    'Upper',
    'a--b',
    'a_b',
    'deletions',
    'signup',
    'a'.repeat(59),
  ]) {
    assert.deepEqual(requestDeletion(dir, { login: 'ada@talos-cloud.local', slug, sub: SUB }, NOW), {
      error: 'invalid',
    });
  }
  assert.deepEqual(requestDeletion(dir, { login: '', slug: 'ada', sub: SUB }, NOW), { error: 'invalid' });
  assert.equal(deletionStatus(dir, '../escape'), null);
});
