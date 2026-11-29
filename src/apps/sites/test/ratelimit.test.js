// The limiter in isolation. What it must not do is grow without bound, and what
// it must not do either is punish the wrong person when the table is full.
const test = require('node:test');
const assert = require('node:assert/strict');

const { createLimiter, clientAddress } = require('../ratelimit');

test('a window allows its quota and then refuses, with a positive retry', () => {
  const limiter = createLimiter({ windowMs: 60_000, max: 5 });
  for (let i = 0; i < 5; i += 1) assert.equal(limiter.take('a', 1_000).allowed, true);
  const refused = limiter.take('a', 1_000);
  assert.equal(refused.allowed, false);
  assert.ok(refused.retryAfterSeconds > 0);
});

test('two clients do not share a bucket', () => {
  const limiter = createLimiter({ windowMs: 60_000, max: 1 });
  assert.equal(limiter.take('a', 1_000).allowed, true);
  assert.equal(limiter.take('a', 1_000).allowed, false);
  assert.equal(limiter.take('b', 1_000).allowed, true);
});

test('a window expires after its length', () => {
  const limiter = createLimiter({ windowMs: 1_000, max: 1 });
  assert.equal(limiter.take('a', 1_000).allowed, true);
  assert.equal(limiter.take('a', 1_500).allowed, false);
  assert.equal(limiter.take('a', 2_000).allowed, true);
});

test('a filled table leaves a live window alone and charges newcomers to overflow', () => {
  const limiter = createLimiter({ windowMs: 60_000, max: 2, maxKeys: 4 });
  for (const key of ['a', 'b', 'c', 'd']) {
    assert.equal(limiter.take(key, 5_000).allowed, true);
  }
  assert.equal(limiter.size, 4);

  // The table is full: 'a' is served from its own window, not evicted for it.
  assert.equal(limiter.take('a', 5_000).allowed, true);
  assert.equal(limiter.size, 4);

  // A stranger shares one overflow bucket, which is bounded like any other.
  assert.equal(limiter.take('newcomer-1', 5_000).allowed, true);
  assert.equal(limiter.take('newcomer-2', 5_000).allowed, true);
  assert.equal(limiter.take('newcomer-3', 5_000).allowed, false);
  assert.equal(limiter.size, 4);
});

test('the table never exceeds maxKeys even after many new keys', () => {
  const limiter = createLimiter({ windowMs: 60_000, max: 1, maxKeys: 8 });
  for (let i = 0; i < 500; i += 1) limiter.take(`k${i}`, 1_000);
  assert.ok(limiter.size <= 8, `size ${limiter.size} exceeded maxKeys`);
});

test('an expired window is swept once the table passes half its cap', () => {
  const limiter = createLimiter({ windowMs: 1_000, max: 1, maxKeys: 4 });
  for (const key of ['a', 'b', 'c']) limiter.take(key, 1_000);
  // Past half the cap, and every window above has expired.
  limiter.take('d', 5_000);
  assert.equal(limiter.size, 1);
});

test('the client address is the right-most forwarded element, which the client cannot set', () => {
  assert.equal(
    clientAddress({
      headers: { 'x-forwarded-for': '203.0.113.9, 198.51.100.7' },
      socket: { remoteAddress: '10.42.0.1' },
    }),
    '198.51.100.7',
  );
});

test('the client address falls back to the socket, then to a placeholder', () => {
  assert.equal(clientAddress({ headers: {}, socket: { remoteAddress: '10.42.0.9' } }), '10.42.0.9');
  assert.equal(clientAddress({ headers: {}, socket: null }), 'unknown');
  assert.equal(clientAddress({ headers: { 'x-forwarded-for': '   ' } }), 'unknown');
});
