// The terms-acceptance store on the shared volume: one keyed file per member,
// readable back exactly, isolated per login, replaced by newer acceptance, and
// honest when the volume cannot be written.
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { key, record, read } = require('../acceptance');

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-acceptance-'));
}

test('an acceptance record round-trips and is keyed by the hashed login', () => {
  const dir = path.join(scratch(), 'acceptances');
  assert.equal(record(dir, 'user1@talos-cloud.local', '2026-12-18', '2026-12-18T09:00:00.000Z'), true);
  const expected = crypto.createHash('sha256').update('user1@talos-cloud.local').digest('hex');
  assert.equal(key('user1@talos-cloud.local'), expected);
  const file = path.join(dir, `${expected}.json`);
  assert.equal(fs.existsSync(file), true);
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
  assert.deepEqual(read(dir, 'user1@talos-cloud.local'), {
    termsVersion: '2026-12-18',
    acceptedAt: '2026-12-18T09:00:00.000Z',
  });
});

test('one login cannot read another and missing records answer null', () => {
  const dir = path.join(scratch(), 'acceptances');
  record(dir, 'user1@talos-cloud.local', '2026-12-18', '2026-12-18T09:00:00.000Z');
  record(dir, 'user2@talos-cloud.local', '2026-12-18', '2026-12-18T10:00:00.000Z');
  assert.equal(read(dir, 'user1@talos-cloud.local').acceptedAt, '2026-12-18T09:00:00.000Z');
  assert.equal(read(dir, 'user2@talos-cloud.local').acceptedAt, '2026-12-18T10:00:00.000Z');
  assert.equal(read(dir, 'user3@talos-cloud.local'), null);
  assert.equal(read(null, 'user1@talos-cloud.local'), null);
  assert.equal(read(dir, ''), null);
});

test('a newer acceptance replaces the earlier version', () => {
  const dir = path.join(scratch(), 'acceptances');
  record(dir, 'user1@talos-cloud.local', '2026-12-18', '2026-12-18T09:00:00.000Z');
  assert.equal(record(dir, 'user1@talos-cloud.local', '2027-01-01', '2027-01-01T08:00:00.000Z'), true);
  assert.equal(read(dir, 'user1@talos-cloud.local').termsVersion, '2027-01-01');
  assert.equal(read(dir, 'user1@talos-cloud.local').acceptedAt, '2027-01-01T08:00:00.000Z');
});

test('a write that cannot be made reports failure and leaves no record', () => {
  const base = scratch();
  const blocker = path.join(base, 'not-a-directory');
  fs.writeFileSync(blocker, 'x');
  const dir = path.join(blocker, 'acceptances');
  assert.equal(record(dir, 'user1@talos-cloud.local', '2026-12-18', '2026-12-18T09:00:00.000Z'), false);
  assert.equal(record(null, 'user1@talos-cloud.local', '2026-12-18'), false);
  assert.equal(record(base, '', '2026-12-18'), false);
  assert.equal(record(base, 'user1@talos-cloud.local', ''), false);
});

test('a corrupt record reads as absent instead of throwing', () => {
  const dir = path.join(scratch(), 'acceptances');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, `${key('user1@talos-cloud.local')}.json`), '{"termsVersion":');
  assert.equal(read(dir, 'user1@talos-cloud.local'), null);
  fs.writeFileSync(path.join(dir, `${key('user1@talos-cloud.local')}.json`), '{"acceptedAt":"x"}');
  assert.equal(read(dir, 'user1@talos-cloud.local'), null);
});
