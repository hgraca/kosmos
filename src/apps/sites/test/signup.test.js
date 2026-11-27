// The sign-up form's authority: what it accepts, and what it sends to Keycloak.
const test = require('node:test');
const assert = require('node:assert/strict');

const { validateSignup, createAccount, RESERVED_HOSTS } = require('../signup');

const ISSUER = 'https://auth.kosmos.local/realms/kosmos';

function valid(overrides = {}) {
  return {
    username: 'ada-lovelace',
    email: 'ada@example.com',
    name: 'Ada Lovelace',
    password: 'analytic-engine',
    ...overrides,
  };
}

test('a well-formed form is accepted and normalised', () => {
  const result = validateSignup(valid({ username: '  Ada-Lovelace ', email: ' ADA@Example.COM ' }));
  assert.deepEqual(result, {
    values: {
      username: 'ada-lovelace',
      email: 'ada@example.com',
      name: 'Ada Lovelace',
      password: 'analytic-engine',
    },
  });
});

test('the login is a hostname, so a platform host is refused', () => {
  for (const reserved of ['auth', 'git', 'www', 'admin']) {
    assert.ok(RESERVED_HOSTS.has(reserved), `${reserved} must be reserved`);
    assert.deepEqual(validateSignup(valid({ username: reserved })), { error: 'username' });
  }
});

test('a login that is not a DNS label is refused', () => {
  for (const username of ['-ada', 'ada-', 'ab', 'a', 'ada_x', 'ada lovelace', '9ada', '']) {
    assert.deepEqual(validateSignup(valid({ username })), { error: 'username' }, username);
  }
});

test('a login may not be another account’s generated organisation', () => {
  // Every account owns `<login>-org`, and the forge shares one namespace between
  // users and organisations: `ada-org` would collide with `ada`'s own org.
  assert.deepEqual(validateSignup(valid({ username: 'ada-org' })), { error: 'username' });
});

test('an address without a domain is refused', () => {
  for (const email of ['ada', 'ada@', '@example.com', 'ada@example', 'ada @example.com', '']) {
    assert.deepEqual(validateSignup(valid({ email })), { error: 'email' }, email);
  }
});

test('a short password is refused', () => {
  assert.deepEqual(validateSignup(valid({ password: 'seven77' })), { error: 'password' });
  assert.equal(validateSignup(valid({ password: 'eight888' })).values.password, 'eight888');
});

test('a nameless or overlong form is refused', () => {
  assert.deepEqual(validateSignup(valid({ name: '   ' })), { error: 'name' });
  assert.deepEqual(validateSignup(valid({ name: 'x'.repeat(81) })), { error: 'name' });
});

// A fake provider that answers like Keycloak does, and records what it was asked.
function provider(options = {}) {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push({ url, init });
    if (url.endsWith('/protocol/openid-connect/token')) {
      return {
        status: 200,
        json: async () => (options.noToken ? {} : { access_token: 'admin-token' }),
      };
    }
    if (url.includes('/admin/realms/kosmos/users?') || url.endsWith('/users')) {
      if (options.duplicate) return { status: 409, headers: { get: () => null }, json: async () => ({}) };
      return {
        status: 201,
        headers: { get: (name) => (name === 'location' ? 'https://auth/users/9f1c' : null) },
        json: async () => ({}),
      };
    }
    if (url.includes('briefRepresentation=true')) {
      // The realm's groups: an organisation whose hostname this login would take.
      return { status: 200, json: async () => options.orgs || [] };
    }
    if (url.includes('/groups?')) {
      if (options.noGroup) return { status: 200, json: async () => [] };
      return { status: 200, json: async () => [{ id: 'g1', name: 'kosmos-users' }] };
    }
    if (init.method === 'PUT') {
      return { status: options.membershipFails ? 500 : 204, json: async () => ({}) };
    }
    if (init.method === 'DELETE') return { status: 204, json: async () => ({}) };
    return { status: 204, json: async () => ({}) };
  };
  return { calls, fetchImpl };
}

const config = (fake) => ({
  issuer: ISSUER,
  clientId: 'signup',
  clientSecret: 'secret',
  fetchImpl: fake.fetchImpl,
});

test('the account carries the person, their password and a verified address', async () => {
  const fake = provider();
  const result = await createAccount(config(fake), validateSignup(valid()).values);
  assert.deepEqual(result, { ok: true, username: 'ada-lovelace' });

  const token = fake.calls[0];
  assert.equal(token.url, `${ISSUER}/protocol/openid-connect/token`);
  assert.match(String(token.init.body), /grant_type=client_credentials/);
  assert.match(String(token.init.body), /client_id=signup/);

  // The admin API sits beside the issuer, not under it: the URL is exact.
  const create = fake.calls.find(
    (call) => call.url === 'https://auth.kosmos.local/admin/realms/kosmos/users',
  );
  assert.ok(create, 'the account must be created at the admin API');
  assert.equal(create.init.method, 'POST');
  assert.equal(create.init.headers.authorization, 'Bearer admin-token');
  const body = JSON.parse(create.init.body);
  assert.equal(body.username, 'ada-lovelace');
  assert.equal(body.email, 'ada@example.com');
  assert.equal(body.firstName, 'Ada Lovelace');
  // Switched off until its membership exists: the seeder provisions enabled
  // accounts, and it must not find this one early.
  assert.equal(body.enabled, false);
  assert.equal(body.emailVerified, true);
  assert.deepEqual(body.credentials, [
    { type: 'password', value: 'analytic-engine', temporary: false },
  ]);

  const groups = fake.calls.find((call) => call.url.includes('search=kosmos-users'));
  assert.equal(
    groups.url,
    'https://auth.kosmos.local/admin/realms/kosmos/groups?search=kosmos-users&exact=true',
  );
  const join = fake.calls.find((call) => call.url.endsWith('/users/9f1c/groups/g1'));
  assert.equal(join.url, 'https://auth.kosmos.local/admin/realms/kosmos/users/9f1c/groups/g1');
  assert.equal(join.init.method, 'PUT');

  // Only after the membership exists is the account switched on.
  const enable = fake.calls.filter((call) => call.url.endsWith('/users/9f1c'));
  const last = enable[enable.length - 1];
  assert.equal(last.init.method, 'PUT');
  assert.deepEqual(JSON.parse(last.init.body), { enabled: true });
});

test('a login or address already taken is reported as taken', async () => {
  const result = await createAccount(config(provider({ duplicate: true })), validateSignup(valid()).values);
  assert.deepEqual(result, { error: 'taken' });
});

test('an unusable provider is reported, never thrown', async () => {
  const offline = { fetchImpl: async () => { throw new Error('ECONNREFUSED'); } };
  assert.deepEqual(await createAccount(config(offline), validateSignup(valid()).values), {
    error: 'unavailable',
  });

  const unauthenticated = provider({ noToken: true });
  assert.deepEqual(await createAccount(config(unauthenticated), validateSignup(valid()).values), {
    error: 'unavailable',
  });
});

test('without the client credentials nothing is attempted', async () => {
  const fake = provider();
  const result = await createAccount({ issuer: ISSUER, clientId: '', clientSecret: '', fetchImpl: fake.fetchImpl }, validateSignup(valid()).values);
  assert.deepEqual(result, { error: 'unavailable' });
  assert.equal(fake.calls.length, 0);
});

test('a provider that answers without a location is asked for the account', async () => {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push(url);
    if (url.endsWith('/protocol/openid-connect/token')) {
      return { status: 200, json: async () => ({ access_token: 'admin-token' }) };
    }
    if (url.endsWith('/users')) return { status: 201, headers: { get: () => null }, json: async () => ({}) };
    if (url.includes('/users?username=')) return { status: 200, json: async () => [{ id: 'abc' }] };
    if (url.includes('/groups?')) return { status: 200, json: async () => [{ id: 'g1', name: 'kosmos-users' }] };
    return { status: 204, json: async () => ({}) };
  };
  const result = await createAccount(
    { issuer: ISSUER, clientId: 'signup', clientSecret: 'secret', fetchImpl },
    validateSignup(valid()).values,
  );
  assert.deepEqual(result, { ok: true, username: 'ada-lovelace' });
  assert.ok(calls.some((url) => url.includes('/users?username=ada-lovelace&exact=true')));
});

test('a login an organisation already answers on is refused before anything exists', async () => {
  // The group's spelling and the hostname differ: the comparison is on the slug.
  for (const name of ['ada-lovelace-admins', 'Ada Lovelace-admins', 'ada_lovelace-admins']) {
    const fake = provider({ orgs: [{ id: 'g2', name }] });
    const result = await createAccount(config(fake), validateSignup(valid()).values);
    assert.deepEqual(result, { error: 'username' }, name);
    assert.equal(
      fake.calls.some((call) => call.init.method === 'POST' && call.url.endsWith('/users')),
      false,
      'nothing may be created for a name an organisation already owns',
    );
  }
});

test('a group that is not an organisation does not claim a hostname', async () => {
  const fake = provider({ orgs: [{ id: 'g3', name: 'kosmos-users' }, { id: 'g4', name: 'someoneelse-admins' }] });
  const result = await createAccount(config(fake), validateSignup(valid()).values);
  assert.deepEqual(result, { ok: true, username: 'ada-lovelace' });
});

test('an account that cannot join the members group is rolled back, not kept', async () => {
  for (const options of [{ membershipFails: true }, { noGroup: true }]) {
    const fake = provider(options);
    const result = await createAccount(config(fake), validateSignup(valid()).values);
    assert.deepEqual(result, { error: 'unavailable' });
    const removed = fake.calls.find((call) => call.init.method === 'DELETE');
    assert.ok(removed, 'the half-made account must be removed');
    assert.match(removed.url, /\/users\/9f1c$/);
  }
});
