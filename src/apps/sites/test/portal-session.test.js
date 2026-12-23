// The portal session watcher: the header swaps controls when a person signs in
// or out, and every page that renders session-owned content follows the same
// answer. A slow response must not repaint a page whose session moved on.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeWindow(origin = 'https://talos-cloud.local') {
  const listeners = new Map();
  return {
    location: { origin },
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    dispatch(type, event = {}) {
      for (const fn of listeners.get(type) || []) fn(event);
    },
  };
}

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

const flush = () => new Promise((resolve) => setImmediate(resolve));

test('a slow earlier answer cannot repaint a page after a newer one', async () => {
  const { watchSession } = await import('../platform/src/lib/portal-session.mjs');
  const window = fakeWindow();
  globalThis.window = window;
  const queue = [];
  globalThis.fetch = () => {
    const pending = deferred();
    queue.push(pending);
    return pending.promise;
  };

  const shown = [];
  const errors = [];
  const refresh = watchSession(
    (session) => shown.push(session),
    () => errors.push(true),
  );

  assert.equal(queue.length, 1);
  const older = queue[0];
  const newer = refresh();
  assert.equal(queue.length, 2);
  queue[1].resolve({ json: async () => ({ signedIn: true, user: 'new' }) });
  await newer;
  assert.deepEqual(shown, [{ signedIn: true, user: 'new' }]);

  older.resolve({ json: async () => ({ signedIn: true, user: 'old' }) });
  await flush();
  assert.deepEqual(shown, [{ signedIn: true, user: 'new' }]);
  assert.deepEqual(errors, []);
});

test('signing out empties the page at once and voids an answer in flight', async () => {
  const { watchSession } = await import('../platform/src/lib/portal-session.mjs');
  const window = fakeWindow();
  globalThis.window = window;
  const queue = [];
  globalThis.fetch = () => {
    const pending = deferred();
    queue.push(pending);
    return pending.promise;
  };

  const shown = [];
  watchSession(
    (session) => shown.push(session),
    () => {},
  );
  assert.equal(queue.length, 1);

  window.dispatch('talos-cloud-signed-out');
  assert.deepEqual(shown, [null]);
  assert.equal(queue.length, 2);

  queue[1].resolve({ json: async () => ({ signedIn: true, user: 'next' }) });
  await flush();
  assert.deepEqual(shown, [null, { signedIn: true, user: 'next' }]);

  // The answer from before the sign-out landed after it, and is discarded.
  queue[0].resolve({ json: async () => ({ signedIn: true, user: 'before' }) });
  await flush();
  assert.deepEqual(shown, [null, { signedIn: true, user: 'next' }]);
});

test('a failed request reports itself instead of posing as signed out', async () => {
  const { watchSession } = await import('../platform/src/lib/portal-session.mjs');
  globalThis.window = fakeWindow();
  globalThis.fetch = async () => {
    throw new Error('offline');
  };

  const shown = [];
  const errors = [];
  watchSession(
    (session) => shown.push(session),
    () => errors.push(true),
  );
  await flush();
  assert.deepEqual(errors, [true]);
  assert.deepEqual(shown, []);

  // Without an error handler the page stays as it is; silence is not a sign-out.
  watchSession((session) => shown.push(session));
  await flush();
  assert.deepEqual(shown, []);
});
