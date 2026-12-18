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
  requestDeletion,
  deletionStatus,
  deletionTokenOwners,
} = require('../deletion');

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'kosmos-deletion-'));
}

const NOW = 1_700_000_000_000;
const SUB = '0193a5c4-7b1e-7c2a-8f00-1234567890ab';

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
    { login: 'ada.lovelace@kosmos.local', slug: 'ada-lovelace', sub: SUB },
    NOW,
  );
  const due = Math.floor(NOW / 1000) + DELETION_DELAY_SECONDS;
  assert.equal(DELETION_DELAY_SECONDS, 24 * 60 * 60);
  assert.deepEqual(result, { dueAt: due, created: true });
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'ada-lovelace.json'), 'utf8'));
  assert.equal(record.login, 'ada.lovelace@kosmos.local');
  assert.equal(record.slug, 'ada-lovelace');
  assert.equal(record.status, 'pending');
  assert.equal(record.dueAt, due);
  assert.equal(record.requestedAt, Math.floor(NOW / 1000));
});

test('a request records the Keycloak subject the session named', () => {
  const dir = scratch();
  const sub = '0193A5C4-7B1E-7C2A-8F00-1234567890AB';
  requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub }, NOW);
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'ada.json'), 'utf8'));
  assert.equal(record.sub, sub.toLowerCase());
  assert.equal(record.login, 'ada@kosmos.local');
});

test('a request without a valid Keycloak subject is refused', () => {
  const dir = scratch();
  for (const sub of ['', 'not-a-uuid', undefined]) {
    assert.deepEqual(
      requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub }, NOW),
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
      login: 'ada@kosmos.local',
      slug: 'ada',
      sub: SUB,
      emails: ['Ada@Kosmos.local', 'recovery@example.com', 'recovery@example.com', ''],
    },
    NOW,
  );
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'ada.json'), 'utf8'));
  const hash = (value) => crypto.createHash('sha256').update(value).digest('hex');
  assert.deepEqual(record.emailHashes, [
    hash('ada@kosmos.local'),
    hash('recovery@example.com'),
  ]);
});

test('a second request keeps the first schedule rather than extending the wait', () => {
  const dir = scratch();
  const first = requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW);
  const second = requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW + 60_000);
  assert.equal(first.created, true);
  assert.equal(second.created, false);
  assert.equal(second.dueAt, first.dueAt);
});

test('a published request leaves no temporary file behind', () => {
  const dir = scratch();
  requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW);
  assert.deepEqual(fs.readdirSync(dir), ['ada.json']);
});

test('a deleted tombstone can be replaced by a new request', () => {
  const dir = scratch();
  requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW);
  const file = path.join(dir, 'ada.json');
  const record = JSON.parse(fs.readFileSync(file, 'utf8'));
  record.status = 'deleted';
  fs.writeFileSync(file, JSON.stringify(record));
  const again = requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW + 86_400_000);
  assert.equal(again.created, true);
  assert.equal(again.dueAt, Math.floor((NOW + 86_400_000) / 1000) + DELETION_DELAY_SECONDS);
});

test('the status reports a pending request and a refused one', () => {
  const dir = scratch();
  assert.equal(deletionStatus(dir, 'ada'), null);
  requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW);
  assert.deepEqual(deletionStatus(dir, 'ada'), {
    status: 'pending',
    dueAt: Math.floor(NOW / 1000) + DELETION_DELAY_SECONDS,
  });
  const file = path.join(dir, 'ada.json');
  const record = JSON.parse(fs.readFileSync(file, 'utf8'));
  record.status = 'failed';
  record.reason = 'token-owner';
  fs.writeFileSync(file, JSON.stringify(record));
  assert.deepEqual(deletionStatus(dir, 'ada'), { status: 'failed', reason: 'token-owner' });
  record.status = 'deleted';
  fs.writeFileSync(file, JSON.stringify(record));
  assert.equal(deletionStatus(dir, 'ada'), null);
  fs.writeFileSync(file, 'not json');
  assert.equal(deletionStatus(dir, 'ada'), null);
});

test('a failed request can be replaced by a new one', () => {
  const dir = scratch();
  requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW);
  const file = path.join(dir, 'ada.json');
  const record = JSON.parse(fs.readFileSync(file, 'utf8'));
  record.status = 'failed';
  record.reason = 'token-owner';
  fs.writeFileSync(file, JSON.stringify(record));
  const again = requestDeletion(dir, { login: 'ada@kosmos.local', slug: 'ada', sub: SUB }, NOW + 60_000);
  assert.equal(again.created, true);
  assert.equal(again.dueAt, Math.floor((NOW + 60_000) / 1000) + DELETION_DELAY_SECONDS);
});

test('the seeder publishes the cached token owners next to the requests', () => {
  const dir = scratch();
  assert.deepEqual(deletionTokenOwners(dir), []);
  fs.writeFileSync(path.join(dir, '.token-owner'), 'kosmos-admin\nold-admin\n');
  assert.deepEqual(deletionTokenOwners(dir), ['kosmos-admin', 'old-admin']);
  fs.writeFileSync(path.join(dir, '.token-owner'), '../bad\nkosmos-admin\n');
  assert.deepEqual(deletionTokenOwners(dir), ['kosmos-admin']);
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
    assert.deepEqual(requestDeletion(dir, { login: 'ada@kosmos.local', slug, sub: SUB }, NOW), {
      error: 'invalid',
    });
  }
  assert.deepEqual(requestDeletion(dir, { login: '', slug: 'ada', sub: SUB }, NOW), { error: 'invalid' });
  assert.equal(deletionStatus(dir, '../escape'), null);
});
