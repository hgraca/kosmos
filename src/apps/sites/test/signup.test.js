// The sign-up form's authority: the address a name may take, and the account it
// describes.
const test = require('node:test');
const assert = require('node:assert/strict');

const { validateSignup, suggestEmail, createAccount, slug } = require('../signup');

const DOMAIN = 'kosmos.local';
const ISSUER = 'https://auth.kosmos.local/realms/kosmos';

const taken = (...addresses) => async (email) => addresses.includes(email);

function valid(overrides = {}) {
  return {
    name: 'Ada Lovelace',
    email: 'ada.lovelace@kosmos.local',
    password: 'analytic-engine',
    ...overrides,
  };
}

// ── the address a name may take ──────────────────────────────────────────────

test('a name becomes first.last, in the platform own domain', async () => {
  assert.deepEqual(await suggestEmail('Ada Lovelace', DOMAIN, taken()), {
    email: 'ada.lovelace@kosmos.local',
  });
});

test('a taken address takes a number, and the number only', async () => {
  assert.deepEqual(
    await suggestEmail('Ada Lovelace', DOMAIN, taken('ada.lovelace@kosmos.local')),
    { email: 'ada.lovelace.1@kosmos.local' },
  );
});

test('a middle name contributes its initial, from the right', async () => {
  // `Aaaa Bbbb Cccc Dddd` -> aaaa.dddd, then aaaa.c.dddd, then aaaa.b.c.dddd.
  const name = 'Ada Byron Clara Lovelace';
  assert.equal((await suggestEmail(name, DOMAIN, taken())).email, 'ada.lovelace@kosmos.local');
  assert.equal(
    (await suggestEmail(name, DOMAIN, taken('ada.lovelace@kosmos.local'))).email,
    'ada.c.lovelace@kosmos.local',
  );
  assert.equal(
    (await suggestEmail(
      name,
      DOMAIN,
      taken('ada.lovelace@kosmos.local', 'ada.c.lovelace@kosmos.local'),
    )).email,
    'ada.b.c.lovelace@kosmos.local',
  );
});

test('every address taken leaves a numbered one', async () => {
  const all = [
    'ada.lovelace@kosmos.local',
    'ada.c.lovelace@kosmos.local',
    'ada.b.c.lovelace@kosmos.local',
  ];
  assert.deepEqual(await suggestEmail('Ada Byron Clara Lovelace', DOMAIN, taken(...all)), {
    email: 'ada.b.c.lovelace.1@kosmos.local',
  });
});

test('one name is not a name, and an unusable one is refused', async () => {
  assert.deepEqual(await suggestEmail('Ada', DOMAIN, taken()), { error: 'name' });
  assert.deepEqual(await suggestEmail('   ', DOMAIN, taken()), { error: 'name' });
  assert.deepEqual(await suggestEmail('!!! ???', DOMAIN, taken()), { error: 'name' });
});

test('a name the platform answers on is skipped, not offered', async () => {
  // "Auth Auth" yields the host `auth-auth`, which is free; the point is that a
  // reserved host is never returned.
  for (const name of ['Auth Auth', 'Git Git', 'Admin Admin']) {
    const suggested = await suggestEmail(name, DOMAIN, taken());
    assert.ok(!['auth', 'git', 'admin'].includes(slug(suggested.email.split('@')[0])), name);
  }
});

// ── what the form accepts ────────────────────────────────────────────────────

test('a well-formed form is accepted', () => {
  assert.deepEqual(validateSignup(valid(), DOMAIN), {
    values: {
      name: 'Ada Lovelace',
      email: 'ada.lovelace@kosmos.local',
      password: 'analytic-engine',
    },
  });
});

test('the address must be one this platform gives out', () => {
  for (const email of ['ada.lovelace@gmail.com', 'ada.lovelace@kosmos.dev', 'ada.lovelace']) {
    assert.deepEqual(validateSignup(valid({ email }), DOMAIN), { error: 'email' }, email);
  }
});

test('an address whose host the platform already answers on is refused', () => {
  for (const email of ['auth@kosmos.local', 'git@kosmos.local', 'admin@kosmos.local']) {
    assert.deepEqual(validateSignup(valid({ email }), DOMAIN), { error: 'email' }, email);
  }
});

test('an address that would own another account organisation is refused', () => {
  // `ada-org` is the organisation every `ada` owns in the forge.
  assert.deepEqual(validateSignup(valid({ email: 'ada-org@kosmos.local' }), DOMAIN), {
    error: 'email',
  });
});

test('a short password or a nameless form is refused', () => {
  assert.deepEqual(validateSignup(valid({ password: 'seven77' }), DOMAIN), { error: 'password' });
  assert.deepEqual(validateSignup(valid({ name: '   ' }), DOMAIN), { error: 'name' });
});

// ── the account it creates ───────────────────────────────────────────────────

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

test('the account is the address, and its forge name its local part', async () => {
  const fake = provider();
  const result = await createAccount(config(fake), validateSignup(valid(), DOMAIN).values);
  assert.deepEqual(result, { ok: true, email: 'ada.lovelace@kosmos.local' });

  const create = fake.calls.find(
    (call) => call.url === 'https://auth.kosmos.local/admin/realms/kosmos/users',
  );
  assert.ok(create, 'the account must be created at the admin API');
  const body = JSON.parse(create.init.body);
  assert.equal(body.username, 'ada.lovelace@kosmos.local');
  assert.equal(body.email, 'ada.lovelace@kosmos.local');
  assert.equal(body.firstName, 'Ada Lovelace');
  assert.equal(body.enabled, false);
  assert.equal(body.emailVerified, true);

  const join = fake.calls.find((call) => call.url.endsWith('/users/9f1c/groups/g1'));
  assert.equal(join.init.method, 'PUT');

  const enable = fake.calls.filter((call) => call.url.endsWith('/users/9f1c'));
  assert.deepEqual(JSON.parse(enable[enable.length - 1].init.body), { enabled: true });
});

test('an address already taken is reported as taken', async () => {
  const result = await createAccount(
    config(provider({ duplicate: true })),
    validateSignup(valid(), DOMAIN).values,
  );
  assert.deepEqual(result, { error: 'taken' });
});

test('a name an organisation already answers on is refused before anything exists', async () => {
  for (const name of ['ada-lovelace-admins', 'Ada Lovelace-admins', 'ada_lovelace-admins']) {
    const fake = provider({ orgs: [{ id: 'g2', name }] });
    const result = await createAccount(config(fake), validateSignup(valid(), DOMAIN).values);
    assert.deepEqual(result, { error: 'email' }, name);
    assert.equal(
      fake.calls.some((call) => call.init.method === 'POST' && call.url.endsWith('/users')),
      false,
      'nothing may be created for a name an organisation already owns',
    );
  }
});

test('an unusable provider is reported, never thrown', async () => {
  const offline = {
    fetchImpl: async () => {
      throw new Error('ECONNREFUSED');
    },
  };
  assert.deepEqual(await createAccount(config(offline), validateSignup(valid(), DOMAIN).values), {
    error: 'unavailable',
  });

  const unauthenticated = provider({ noToken: true });
  assert.deepEqual(
    await createAccount(config(unauthenticated), validateSignup(valid(), DOMAIN).values),
    { error: 'unavailable' },
  );
});

test('an account that cannot join the members group is rolled back, not kept', async () => {
  for (const options of [{ membershipFails: true }, { noGroup: true }]) {
    const fake = provider(options);
    const result = await createAccount(config(fake), validateSignup(valid(), DOMAIN).values);
    assert.deepEqual(result, { error: 'unavailable' });
    const removed = fake.calls.find((call) => call.init.method === 'DELETE');
    assert.ok(removed, 'the half-made account must be removed');
  }
});
