const test = require('node:test');
const assert = require('node:assert/strict');

const { uuidv7 } = require('../uuidv7');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

function timestampOf(id) {
  return BigInt(`0x${id.replace(/-/g, '').slice(0, 12)}`);
}

test('a voucher id is a well-formed UUID version 7', () => {
  const id = uuidv7();
  assert.match(id, UUID);
  assert.equal(id[14], '7');
  assert.match(id[19], /[89ab]/);
});

test('the first 48 bits are the unix millisecond timestamp', () => {
  const now = 1_734_567_890_123;
  assert.equal(timestampOf(uuidv7(now)), BigInt(now));
});

test('the timestamp follows the clock by default', () => {
  const before = Date.now();
  const id = uuidv7();
  const after = Date.now();
  const stamp = Number(timestampOf(id));
  assert.ok(stamp >= before && stamp <= after);
});

test('ids minted in the same millisecond do not collide', () => {
  const ids = new Set(Array.from({ length: 1000 }, () => uuidv7(1_734_567_890_123)));
  assert.equal(ids.size, 1000);
});
