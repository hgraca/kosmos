// The rule every route depends on: a session may act only while it is younger
// than the token it was built from. A refactor that keeps the route's strings and
// drops the check used to stay green; this is what fails instead.
const test = require('node:test');
const assert = require('node:assert/strict');

const { usableSession } = require('../session-guard');

const TTL = 8 * 60 * 60 * 1000;

test('a session is usable only while it is younger than its token', () => {
  const now = 1_000_000;

  assert.equal(usableSession({ obtained: now }, now, TTL), true);
  assert.equal(usableSession({ obtained: now - TTL }, now, TTL), true, 'the edge is still inside');
  assert.equal(usableSession({ obtained: now - TTL - 1 }, now, TTL), false);
});

test('nothing to authenticate with is never usable', () => {
  assert.equal(usableSession(null, 1_000_000, TTL), false);
  assert.equal(usableSession(undefined, 1_000_000, TTL), false);
  // A record without the moment it was made cannot be judged, so it is refused
  // rather than trusted forever.
  assert.equal(usableSession({}, 1_000_000, TTL), false);
  assert.equal(usableSession({ obtained: 0 }, 1_000_000, TTL), false);
});
