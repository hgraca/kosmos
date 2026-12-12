// The generator against RFC 6238's own vectors, with its standard secret.
//
// The spec itself can only show that a live provider accepted a code; a wrong
// generator and a wrong clock can agree with each other. These fixed answers do
// not depend on the provider.

const test = require('node:test');
const assert = require('node:assert/strict');

const { base32Decode, totp } = require('./totp');

// "12345678901234567890", the ASCII seed RFC 6238 uses.
const SECRET = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';

test('decodes a base32 secret into its bytes', () => {
  assert.equal(base32Decode(SECRET).subarray(0, 5).toString(), '12345');
});

test('matches RFC 6238 at every example timestamp', () => {
  const vectors = [
    [59, '94287082'],
    [1111111109, '07081804'],
    [1111111111, '14050471'],
    [1234567890, '89005924'],
    [2000000000, '69279037'],
    [20000000000, '65353130'],
  ];
  for (const [seconds, expected] of vectors) {
    assert.equal(totp(SECRET, { at: seconds * 1000, digits: 8 }), expected, `T=${seconds}`);
  }
});

test('a six-digit code keeps the last six digits of the eight-digit one', () => {
  assert.equal(totp(SECRET, { at: 59 * 1000 }), '287082');
});
