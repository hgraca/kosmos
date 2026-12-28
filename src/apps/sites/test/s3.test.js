const test = require('node:test');
const assert = require('node:assert/strict');

const { signV4, objectPath, amzDateOf, createS3Client, sha256Hex } = require('../s3');

const CREDS = { accessKeyId: 'GK0123', secretAccessKey: 'secret-value' };
const DATE = new Date('2026-01-02T03:04:05.000Z');
const KEY = '0193a5c4-7b1e-7c2a-8f00-1234567890ab.png';

test('the SigV4 timestamp has the fixed form', () => {
  assert.equal(amzDateOf(DATE), '20260102T030405Z');
});

test('a signed PUT carries the credential scope and the payload hash', () => {
  const body = Buffer.from('png-bytes');
  const headers = signV4({
    method: 'PUT',
    host: 'garage:3900',
    path: objectPath('feedback-attachments', KEY),
    headers: { 'content-type': 'image/png' },
    payload: body,
    ...CREDS,
    date: DATE,
  });
  assert.equal(headers.host, 'garage:3900');
  assert.equal(headers['x-amz-date'], '20260102T030405Z');
  assert.equal(headers['x-amz-content-sha256'], sha256Hex(body));
  assert.equal(headers['content-type'], 'image/png');
  assert.match(
    headers.authorization,
    /^AWS4-HMAC-SHA256 Credential=GK0123\/20260102\/talos-cloud\/s3\/aws4_request, SignedHeaders=/,
  );
  assert.match(headers.authorization, /host;x-amz-content-sha256;x-amz-date/);
  assert.match(headers.authorization, /content-type/);
  assert.match(headers.authorization, /, Signature=[0-9a-f]{64}$/);
});

test('the signature changes with the method, path, body, date and secret', () => {
  const sign = (overrides = {}) =>
    signV4({
      method: 'GET',
      host: 'garage:3900',
      path: '/feedback-attachments/a',
      payload: Buffer.alloc(0),
      ...CREDS,
      date: DATE,
      ...overrides,
    }).authorization;
  const base = sign();
  assert.notEqual(sign({ method: 'DELETE' }), base);
  assert.notEqual(sign({ path: '/feedback-attachments/b' }), base);
  assert.notEqual(sign({ payload: Buffer.from('x') }), base);
  assert.notEqual(sign({ date: new Date('2026-01-02T03:04:06.000Z') }), base);
  assert.notEqual(sign({ secretAccessKey: 'another' }), base);
  assert.notEqual(sign({ accessKeyId: 'GK9999' }), base);
  assert.equal(sign(), base, 'the same input signs the same way');
});

test('a GET signs no content-type unless the caller sends one', () => {
  const headers = signV4({
    method: 'GET',
    host: 'garage:3900',
    path: '/feedback-attachments/a',
    ...CREDS,
    date: DATE,
  });
  assert.equal(headers['content-type'], undefined);
  assert.doesNotMatch(headers.authorization, /content-type/);
});

test('an object path is path-style and keeps the key a single segment', () => {
  assert.equal(
    objectPath('feedback-attachments', KEY),
    `/feedback-attachments/${KEY}`,
  );
  assert.equal(objectPath('b', 'a/b'), '/b/a/b');
  assert.equal(objectPath('b', 'a b'), '/b/a%20b');
});

test('the client signs and sends a PUT with the body', async () => {
  const calls = [];
  const client = createS3Client({
    endpoint: 'http://garage:3900',
    bucket: 'feedback-attachments',
    ...CREDS,
    fetchImpl: async (url, init) => {
      calls.push({ url, init });
      return { ok: true, status: 200 };
    },
  });
  await client.put(KEY, Buffer.from('bytes'), 'image/png');
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, `http://garage:3900/feedback-attachments/${KEY}`);
  assert.equal(calls[0].init.method, 'PUT');
  assert.equal(calls[0].init.headers['content-type'], 'image/png');
  assert.equal(calls[0].init.headers.authorization.startsWith('AWS4-HMAC-SHA256 '), true);
  assert.equal(calls[0].init.body.toString(), 'bytes');
});

test('the client sends GET and DELETE without a body', async () => {
  const calls = [];
  const client = createS3Client({
    endpoint: 'http://garage:3900',
    bucket: 'feedback-attachments',
    ...CREDS,
    fetchImpl: async (url, init) => {
      calls.push({ url, init });
      return { ok: true, status: 204 };
    },
  });
  await client.get(KEY);
  await client.delete(KEY);
  assert.equal(calls[0].init.method, 'GET');
  assert.equal(calls[0].init.body, undefined);
  assert.equal(calls[1].init.method, 'DELETE');
  assert.equal(calls[1].init.body, undefined);
  assert.equal(calls[0].url, calls[1].url);
});

test('a malformed endpoint is refused when the client is built', () => {
  assert.throws(
    () =>
      createS3Client({
        endpoint: 'not a url',
        bucket: 'b',
        ...CREDS,
        fetchImpl: async () => ({ ok: true }),
      }),
    /Invalid URL/,
  );
});
