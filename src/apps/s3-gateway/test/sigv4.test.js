const test = require('node:test');
const assert = require('node:assert/strict');
const {
  sha256Hex,
  canonicalQuery,
  signRequest,
  parseAuthorization,
  verifySignature,
} = require('../sigv4');

test('canonical query sorts and keeps bare parameters', () => {
  assert.equal(canonicalQuery('b=2&a=1'), 'a=1&b=2');
  assert.equal(canonicalQuery('uploads'), 'uploads=');
  assert.equal(canonicalQuery(''), '');
  assert.equal(canonicalQuery('list-type=2&prefix=a%2Fb'), 'list-type=2&prefix=a%2Fb');
  // Decoded pairs are RFC3986-encoded before sorting, whatever case the raw
  // query used for its escapes.
  assert.equal(canonicalQuery('prefix=a%2fb&list-type=2'), 'list-type=2&prefix=a%2Fb');
  assert.equal(canonicalQuery('prefix=a%20b'), 'prefix=a%20b');
  assert.equal(canonicalQuery('x=a+b'), 'x=a%2Bb');
  assert.equal(canonicalQuery('x=a%7eb'), 'x=a~b');
});

test('a signed request verifies against the same secret', () => {
  const date = new Date();
  const payloadHash = sha256Hex('hello');
  const headers = signRequest({
    method: 'PUT',
    host: 's3.talos-cloud.local',
    path: '/bucket/key.txt',
    query: '',
    headers: { 'content-type': 'text/plain' },
    payloadHash,
    region: 'talos-cloud',
    accessKeyId: 'GKABC',
    secretAccessKey: 'secret',
    date,
  });
  const parsed = parseAuthorization(headers.authorization);
  assert.equal(parsed.accessKeyId, 'GKABC');
  assert.equal(parsed.region, 'talos-cloud');
  assert.deepEqual(parsed.signedHeaderNames.includes('content-type'), true);
  assert.equal(parsed.signedHeaderNames.includes('x-amz-date'), true, 'x-amz-date must be signed');
  const valid = verifySignature({
    method: 'PUT',
    path: '/bucket/key.txt',
    query: '',
    headers,
    parsed,
    payloadHash,
    secretAccessKey: 'secret',
    now: date.getTime(),
  });
  assert.equal(valid, true);
});

test('a tampered path or payload hash fails verification', () => {
  const date = new Date();
  const payloadHash = sha256Hex('hello');
  const headers = signRequest({
    method: 'PUT',
    host: 's3.talos-cloud.local',
    path: '/bucket/key.txt',
    query: '',
    payloadHash,
    region: 'talos-cloud',
    accessKeyId: 'GKABC',
    secretAccessKey: 'secret',
    date,
  });
  const parsed = parseAuthorization(headers.authorization);
  const wrongPath = verifySignature({
    method: 'PUT',
    path: '/bucket/other.txt',
    query: '',
    headers,
    parsed,
    payloadHash,
    secretAccessKey: 'secret',
    now: date.getTime(),
  });
  assert.equal(wrongPath, false);
  const wrongHash = verifySignature({
    method: 'PUT',
    path: '/bucket/key.txt',
    query: '',
    headers,
    parsed,
    payloadHash: sha256Hex('other'),
    secretAccessKey: 'secret',
    now: date.getTime(),
  });
  assert.equal(wrongHash, false);
  const wrongSecret = verifySignature({
    method: 'PUT',
    path: '/bucket/key.txt',
    query: '',
    headers,
    parsed,
    payloadHash,
    secretAccessKey: 'different',
    now: date.getTime(),
  });
  assert.equal(wrongSecret, false);
});

test('a stale signature is refused', () => {
  const date = new Date(Date.now() - 60 * 60 * 1000);
  const payloadHash = sha256Hex('');
  const headers = signRequest({
    method: 'GET',
    host: 's3.talos-cloud.local',
    path: '/',
    query: '',
    payloadHash,
    region: 'talos-cloud',
    accessKeyId: 'GKABC',
    secretAccessKey: 'secret',
    date,
  });
  const parsed = parseAuthorization(headers.authorization);
  assert.equal(
    verifySignature({
      method: 'GET',
      path: '/',
      query: '',
      headers,
      parsed,
      payloadHash,
      secretAccessKey: 'secret',
    }),
    false,
  );
});
