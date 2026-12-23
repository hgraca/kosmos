// The comparisons that decide whether a signature or a state value is ours. They
// must answer the same question in the same time, whatever misses.
// `server` refuses to load without a realm issuer; the modules under test do
// not care which one it is.
process.env.KC_ISSUER ??= 'https://auth.talos-cloud.local/realms/talos-cloud';
const test = require('node:test');
const assert = require('node:assert/strict');

const { sameSecret } = require('../server');

test('an identical value matches', () => {
  assert.equal(sameSecret('abc123', 'abc123'), true);
});

test('a near miss does not, and does not throw on equal lengths', () => {
  assert.equal(sameSecret('abc124', 'abc123'), false);
});

test('a different length does not, and does not reach timingSafeEqual', () => {
  // timingSafeEqual throws on unequal lengths; the guard has to answer first.
  assert.equal(sameSecret('abc', 'abcdef'), false);
  assert.equal(sameSecret('abcdef', 'abc'), false);
});

test('an empty side never matches', () => {
  assert.equal(sameSecret('', ''), false);
  assert.equal(sameSecret('abc', ''), false);
  assert.equal(sameSecret('', 'abc'), false);
  assert.equal(sameSecret(undefined, 'abc'), false);
  assert.equal(sameSecret('abc', undefined), false);
});
