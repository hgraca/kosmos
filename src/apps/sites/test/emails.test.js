// The former-address history: every recovery address an account has carried,
// keyed by the hashed login, so erasure can reach records made under an old one.
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { key, fileFor, read, record } = require('../emails');

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-emails-'));
}

test('an address is recorded once, normalised and isolated per login', () => {
  const dir = path.join(scratch(), 'emails');
  assert.equal(record(dir, 'user1@talos-cloud.local', ' First@Example.com '), true);
  assert.equal(record(dir, 'user1@talos-cloud.local', 'first@example.com'), true);
  assert.equal(record(dir, 'user2@talos-cloud.local', 'second@example.com'), true);
  assert.deepEqual(read(dir, 'user1@talos-cloud.local'), ['first@example.com']);
  assert.deepEqual(read(dir, 'user2@talos-cloud.local'), ['second@example.com']);
  assert.deepEqual(read(dir, 'user3@talos-cloud.local'), []);
  assert.deepEqual(read(dir, ''), []);
  assert.equal(fs.readFileSync(fileFor(dir, 'user1@talos-cloud.local'), 'utf8'), 'first@example.com\n');
  assert.equal(key('user1@talos-cloud.local'), crypto.createHash('sha256').update('user1@talos-cloud.local').digest('hex'));
  const file = fileFor(dir, 'user1@talos-cloud.local');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
});

test('a sequence of address changes keeps every former address in order', () => {
  const dir = path.join(scratch(), 'emails');
  record(dir, 'user1@talos-cloud.local', 'one@example.com');
  record(dir, 'user1@talos-cloud.local', 'two@example.com');
  assert.deepEqual(read(dir, 'user1@talos-cloud.local'), ['one@example.com', 'two@example.com']);
});

test('a corrupt history reads as an error and is not overwritten', () => {
  const dir = path.join(scratch(), 'emails');
  fs.mkdirSync(dir, { recursive: true });
  const file = fileFor(dir, 'user1@talos-cloud.local');
  fs.writeFileSync(file, '{"not":"a list"}\n');
  assert.throws(() => read(dir, 'user1@talos-cloud.local'), /malformed/);
  assert.equal(record(dir, 'user1@talos-cloud.local', 'new@example.com'), false);
  assert.equal(fs.readFileSync(file, 'utf8'), '{"not":"a list"}\n');
});

test('the history is append-only so concurrent writers do not lose an address', () => {
  const dir = path.join(scratch(), 'emails');
  record(dir, 'user1@talos-cloud.local', 'first@example.com');
  fs.appendFileSync(fileFor(dir, 'user1@talos-cloud.local'), 'second@example.com\n');
  assert.deepEqual(read(dir, 'user1@talos-cloud.local'), ['first@example.com', 'second@example.com']);
  const raw = fs.readFileSync(fileFor(dir, 'user1@talos-cloud.local'), 'utf8');
  assert.equal(raw, 'first@example.com\nsecond@example.com\n');
});

test('a write that cannot be made reports failure', () => {
  const base = scratch();
  const blocker = path.join(base, 'not-a-directory');
  fs.writeFileSync(blocker, 'x');
  assert.equal(record(path.join(blocker, 'emails'), 'user1@talos-cloud.local', 'a@example.com'), false);
  assert.equal(record(null, 'user1@talos-cloud.local', 'a@example.com'), false);
  assert.equal(record(base, '', 'a@example.com'), false);
  assert.equal(record(base, 'user1@talos-cloud.local', ''), false);
});
