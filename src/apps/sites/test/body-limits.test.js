// Both directions are bounded, and the bound must hold without reading the whole
// body first — a cap that only rejects after buffering is the defect it replaces.
// `server` refuses to load without a realm issuer; the modules under test do
// not care which one it is.
process.env.KC_ISSUER ??= 'https://auth.talos-cloud.local/realms/talos-cloud';
const test = require('node:test');
const assert = require('node:assert/strict');

const { readBody, readUpstream } = require('../server');

// A body whose iterator throws when touched. If the cap is enforced from the
// declared length, this is never consumed.
function untouchedRequest(headers) {
  return {
    headers,
    [Symbol.asyncIterator]() {
      throw new Error('the body was read before the cap was applied');
    },
  };
}

// A body of `chunks` that records whether it was cancelled or read to the end.
function recordingRequest(chunks, headers = {}) {
  let index = 0;
  const state = { cancelled: false, exhausted: false };
  return {
    state,
    headers,
    [Symbol.asyncIterator]() {
      return {
        next() {
          if (index >= chunks.length) {
            state.exhausted = true;
            return Promise.resolve({ done: true });
          }
          return Promise.resolve({ done: false, value: chunks[index++] });
        },
        return() {
          state.cancelled = true;
          return Promise.resolve({ done: true });
        },
      };
    },
  };
}

function upstreamBody(chunks, headers = {}) {
  let index = 0;
  const body = {
    cancelled: false,
    cancel() {
      body.cancelled = true;
      return Promise.resolve();
    },
    [Symbol.asyncIterator]() {
      return {
        next() {
          if (body.cancelled || index >= chunks.length) {
            return Promise.resolve({ done: true });
          }
          return Promise.resolve({ done: false, value: chunks[index++] });
        },
        return() {
          body.cancelled = true;
          return Promise.resolve({ done: true });
        },
      };
    },
  };
  return { headers: new Headers(headers), body };
}

test('readBody refuses a declared length above the cap without reading the body', async () => {
  const result = await readBody(untouchedRequest({ 'content-length': '4096' }), 1024);
  assert.deepEqual(result, { ok: false, status: 413 });
});

test('readBody abandons a chunked body the moment the running total passes the cap', async () => {
  const request = recordingRequest([Buffer.alloc(600), Buffer.alloc(600)]);
  const result = await readBody(request, 1000);
  assert.deepEqual(result, { ok: false, status: 413 });
  assert.equal(request.state.cancelled, true, 'the source must be cancelled');
  assert.equal(request.state.exhausted, false, 'the second chunk must never be read');
});

test('readBody returns the body when it fits', async () => {
  const result = await readBody(recordingRequest([Buffer.from('ab'), Buffer.from('cd')]), 1024);
  assert.equal(result.ok, true);
  assert.equal(result.body.toString(), 'abcd');
});

test('readBody answers 400 when the request dies mid-read', async () => {
  const request = {
    headers: {},
    [Symbol.asyncIterator]() {
      return {
        next() {
          return Promise.reject(new Error('client went away'));
        },
      };
    },
  };
  assert.deepEqual(await readBody(request, 1024), { ok: false, status: 400 });
});

test('readUpstream refuses a declared reply length above the cap and cancels it', async () => {
  const upstream = upstreamBody([Buffer.alloc(4096)], { 'content-length': '4096' });
  assert.deepEqual(await readUpstream(upstream, 1024), { ok: false });
  assert.equal(upstream.body.cancelled, true);
});

test('readUpstream abandons a chunked reply at the cap and cancels the source', async () => {
  const upstream = upstreamBody([Buffer.alloc(600), Buffer.alloc(600), Buffer.alloc(600)]);
  assert.deepEqual(await readUpstream(upstream, 1000), { ok: false });
  assert.equal(upstream.body.cancelled, true);
});

test('readUpstream treats an empty reply as an empty buffer, not a failure', async () => {
  assert.deepEqual(await readUpstream({ headers: new Headers(), body: null }, 1024), {
    ok: true,
    body: Buffer.alloc(0),
  });
});

test('readUpstream reports a missing upstream as a failure', async () => {
  assert.deepEqual(await readUpstream(null, 1024), { ok: false });
});
