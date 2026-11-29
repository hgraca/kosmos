// The hostname a login answers on is its address's local part reduced to a DNS
// label, while the forge account keeps the local part verbatim. The platform's
// pages share one implementation so the two cannot drift.
const test = require('node:test');
const assert = require('node:assert/strict');

test('the local part of an address becomes the DNS label the site answers on', async () => {
  const { hostnameOf } = await import('../platform/src/lib/hostname.mjs');

  // A dotted local part is a legal forge username but not a legal label.
  assert.equal(hostnameOf('aaaa.dddd'), 'aaaa-dddd');
  assert.equal(hostnameOf('first.last'), 'first-last');
  // A plain name is already a label, and case never reaches the hostname.
  assert.equal(hostnameOf('user1'), 'user1');
  assert.equal(hostnameOf('AAAA.DDDD'), 'aaaa-dddd');
  // Separators collapse, and nothing may begin or end the label.
  assert.equal(hostnameOf('a_b'), 'a-b');
  assert.equal(hostnameOf('--x--'), 'x');
  assert.equal(hostnameOf('a..b'), 'a-b');
  // Nothing to name is not an error: the caller decides what to render.
  assert.equal(hostnameOf(''), '');
  assert.equal(hostnameOf(undefined), '');
});

test('only a label the resolver accepts may be offered as a host', async () => {
  const { isHostname } = await import('../platform/src/lib/hostname.mjs');

  assert.equal(isHostname('aaaa-dddd'), true);
  assert.equal(isHostname('user1'), true);
  // Nothing to resolve, a label that starts or ends wrong, one too short or long.
  assert.equal(isHostname(''), false);
  assert.equal(isHostname('a'), false);
  assert.equal(isHostname('-x'), false);
  assert.equal(isHostname('x-'), false);
  assert.equal(isHostname(`${'a'.repeat(64)}`), false);
  assert.equal(isHostname(undefined), false);
});
