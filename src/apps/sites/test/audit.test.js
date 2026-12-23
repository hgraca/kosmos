const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { ACTIONS, auditPath, record } = require('../audit');

test('an audit entry is appended as one JSON line with whitelisted fields', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-audit-'));
  try {
    assert.equal(
      record(dir, {
        actor: 'user1@talos-cloud.local',
        subject: 'sub-1',
        action: 'deletion.request',
        outcome: 'pending',
        password: 'must-not-be-written',
        token: 'must-not-be-written',
      }),
      true,
    );
    record(dir, { actor: 'user1@talos-cloud.local', action: 'export.request' });
    const lines = fs.readFileSync(auditPath(dir), 'utf8').trim().split('\n');
    assert.equal(lines.length, 2);
    const first = JSON.parse(lines[0]);
    assert.equal(first.actor, 'user1@talos-cloud.local');
    assert.equal(first.subject, 'sub-1');
    assert.equal(first.action, 'deletion.request');
    assert.equal(first.outcome, 'pending');
    assert.equal(typeof first.at, 'string');
    assert.equal(first.password, undefined);
    assert.equal(first.token, undefined);
    assert.equal(JSON.parse(lines[1]).outcome, 'ok');
    assert.equal(fs.statSync(auditPath(dir)).mode & 0o777, 0o600);
    assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('unknown actions and missing actors are refused', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-audit-'));
  try {
    assert.equal(record(dir, { actor: 'someone', action: 'made.up' }), false);
    assert.equal(record(dir, { action: 'export.request' }), false);
    assert.equal(record(null, { actor: 'a', action: 'export.request' }), false);
    assert.ok(ACTIONS.has('rectification.password'));
    assert.equal(fs.existsSync(auditPath(dir)), false);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
