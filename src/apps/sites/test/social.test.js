// The external-provider catalogue: what the portal offers, the exchange it runs
// against a provider, and the signed values that carry the result.
const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const crypto = require('node:crypto');
const {
  PROVIDERS,
  renderCatalog,
  loadProviders,
  providersForPage,
  authorizeUrl,
  stateCookie,
  exchange,
  sealValue,
  openValue,
} = require('../social');

const localEnv = { TALOS_CLOUD_ENV: 'local', TALOS_CLOUD_ISSUER: 'https://auth.talos-cloud.local/realms/talos-cloud' };

function listen(handler) {
  return new Promise((resolve) => {
    const server = http.createServer(handler);
    server.listen(0, '127.0.0.1', () => {
      const { port } = server.address();
      resolve({ server, base: `http://127.0.0.1:${port}` });
    });
  });
}

function json(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}

test('local points every provider at the stub IdP', () => {
  const catalog = renderCatalog(localEnv, 'stub-secret');
  assert.equal(Object.keys(catalog.providers).length, PROVIDERS.length);
  assert.deepEqual(catalog.stub.users.map((user) => user.email), [
    'social1@example.com',
    'social2@example.com',
  ]);
  for (const def of PROVIDERS) {
    const config = catalog.providers[def.alias];
    assert.equal(config.providerId, 'oidc');
    assert.equal(config.kind, 'oidc');
    assert.equal(config.clientId, 'talos-cloud-social');
    assert.equal(config.clientSecret, 'stub-secret');
    assert.equal(
      config.authorizeUrl,
      'https://auth.talos-cloud.local/realms/social-stub/protocol/openid-connect/auth',
    );
    assert.equal(
      config.tokenUrl,
      'http://keycloak:8080/realms/social-stub/protocol/openid-connect/token',
    );
    assert.equal(config.issuer, 'https://auth.talos-cloud.local/realms/social-stub');
    assert.equal(config.label, def.label);
  }
});

test('only providers with credentials exist outside local', () => {
  const catalog = renderCatalog({
    TALOS_CLOUD_ENV: 'staging',
    SOCIAL_GOOGLE_CLIENT_ID: 'google-id',
    SOCIAL_GOOGLE_CLIENT_SECRET: 'google-secret',
    SOCIAL_GITHUB_CLIENT_ID: 'github-id',
    SOCIAL_GITHUB_CLIENT_SECRET: 'github-secret',
    SOCIAL_APPLE_CLIENT_ID: 'apple-id',
    SOCIAL_APPLE_CLIENT_SECRET: 'apple-secret',
    SOCIAL_OIDC_CLIENT_ID: 'oidc-id',
    SOCIAL_OIDC_CLIENT_SECRET: 'oidc-secret',
    SOCIAL_OIDC_AUTHORIZE_URL: 'https://id.example/authorize',
    SOCIAL_OIDC_TOKEN_URL: 'https://id.example/token',
    SOCIAL_OIDC_USERINFO_URL: 'https://id.example/userinfo',
    SOCIAL_OIDC_ISSUER: 'https://id.example',
  });
  assert.equal(catalog.stub, undefined);
  assert.deepEqual(Object.keys(catalog.providers).sort(), ['apple', 'github', 'google', 'oidc']);
  assert.equal(catalog.providers.google.providerId, 'google');
  assert.equal(catalog.providers.google.authorizeUrl, 'https://accounts.google.com/o/oauth2/v2/auth');
  assert.equal(catalog.providers.apple.providerId, 'oidc');
  assert.equal(catalog.providers.apple.jwksUrl, 'https://appleid.apple.com/auth/keys');
  assert.equal(catalog.providers.oidc.issuer, 'https://id.example');
  assert.equal(catalog.providers.oidc.providerId, 'oidc');
});

test('a generic OIDC provider without endpoints is not offered', () => {
  const catalog = renderCatalog({
    TALOS_CLOUD_ENV: 'staging',
    SOCIAL_OIDC_CLIENT_ID: 'id',
    SOCIAL_OIDC_CLIENT_SECRET: 'secret',
  });
  assert.equal(catalog.providers.oidc, undefined);
});

test('the environment credentials are read back, unknown aliases dropped', () => {
  const raw = JSON.stringify({
    providers: {
      google: {
        label: 'Google',
        kind: 'oidc',
        clientId: 'id',
        clientSecret: 'secret',
        authorizeUrl: 'https://accounts.google.com/o/oauth2/v2/auth',
        tokenUrl: 'https://oauth2.googleapis.com/token',
        userinfoUrl: 'https://openidconnect.googleapis.com/v1/userinfo',
        scope: 'openid profile email',
      },
      evil: { clientId: 'x', clientSecret: 'y' },
      broken: { clientId: 'x' },
    },
  });
  const catalog = loadProviders(raw);
  assert.deepEqual(Object.keys(catalog.providers), ['google']);
  assert.equal(catalog.providers.google.label, 'Google');
  assert.deepEqual(loadProviders('not json'), { providers: {}, stub: null });
  assert.deepEqual(loadProviders(''), { providers: {}, stub: null });
});

test('the page lists what a sign-up can use, in catalogue order', () => {
  const catalog = renderCatalog({
    TALOS_CLOUD_ENV: 'staging',
    SOCIAL_GOOGLE_CLIENT_ID: 'id',
    SOCIAL_GOOGLE_CLIENT_SECRET: 'secret',
    SOCIAL_TWITTER_CLIENT_ID: 'tw-id',
    SOCIAL_TWITTER_CLIENT_SECRET: 'tw-secret',
  });
  assert.deepEqual(providersForPage(catalog), [
    { alias: 'google', label: 'Google', href: '/signup/oidc/google/start' },
  ]);
});

test('the authorize URL carries the client, redirect, state, nonce and scope', () => {
  const target = new URL(
    authorizeUrl(
      {
        kind: 'oidc',
        authorizeUrl: 'https://accounts.google.com/o/oauth2/v2/auth',
        clientId: 'the-client',
        scope: 'openid profile email',
      },
      {
        redirectUri: 'https://talos-cloud.local/signup/oidc/google/callback',
        state: 'the-state',
        nonce: 'the-nonce',
      },
    ),
  );
  assert.equal(target.searchParams.get('response_type'), 'code');
  assert.equal(target.searchParams.get('client_id'), 'the-client');
  assert.equal(target.searchParams.get('redirect_uri'), 'https://talos-cloud.local/signup/oidc/google/callback');
  assert.equal(target.searchParams.get('state'), 'the-state');
  assert.equal(target.searchParams.get('nonce'), 'the-nonce');
  assert.equal(target.searchParams.get('scope'), 'openid profile email');
});

test('the signed value survives a round trip and refuses tampering or expiry', () => {
  const sealed = sealValue('key', { provider: 'google', sub: '1', email: 'a@example.com' }, 60);
  const opened = openValue('key', sealed);
  assert.equal(opened.provider, 'google');
  assert.equal(opened.email, 'a@example.com');
  assert.equal(openValue('other-key', sealed), null);
  const [body] = sealed.split('.');
  const forged = Buffer.from(JSON.stringify({ provider: 'github', exp: 9999999999 })).toString(
    'base64url',
  );
  assert.equal(openValue('key', `${forged}.${sealed.split('.')[1]}`), null);
  assert.equal(openValue('key', `${body}.like-${sealed.split('.')[1]}`), null);
  const expired = sealValue('key', { provider: 'google' }, -1);
  assert.equal(openValue('key', expired), null);
});

test('an OIDC exchange returns the verified provider identity', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    if (req.url === '/userinfo') {
      assert.equal(req.headers.authorization, 'Bearer token');
      return json(res, 200, {
        sub: 'google-sub',
        email: 'Ada@Example.com',
        email_verified: true,
        name: '  Ada   Lovelace ',
      });
    }
    json(res, 404, {});
  });
  try {
    const provider = {
      alias: 'google',
      kind: 'oidc',
      clientId: 'id',
      clientSecret: 'secret',
      tokenUrl: `${base}/token`,
      userinfoUrl: `${base}/userinfo`,
      emailVerification: 'claim',
    };
    const result = await exchange(provider, {
      code: 'code',
      redirectUri: 'https://talos-cloud.local/signup/oidc/google/callback',
    });
    assert.deepEqual(result.identity, {
      provider: 'google',
      sub: 'google-sub',
      email: 'ada@example.com',
      emailVerified: true,
      name: 'Ada Lovelace',
    });
  } finally {
    server.close();
  }
});

test('an unverified address is refused', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    return json(res, 200, { sub: '1', email: 'a@example.com', email_verified: false });
  });
  try {
    const result = await exchange(
      {
        alias: 'google',
        kind: 'oidc',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        userinfoUrl: `${base}/userinfo`,
        emailVerification: 'claim',
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result, { error: 'provider_unverified' });
  } finally {
    server.close();
  }
});

test('a provider without an address cannot be used for sign-up', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    return json(res, 200, { sub: '1', name: 'Someone' });
  });
  try {
    const result = await exchange(
      {
        alias: 'github',
        kind: 'oidc',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        userinfoUrl: `${base}/userinfo`,
        emailVerification: 'claim',
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result, { error: 'provider_email' });
  } finally {
    server.close();
  }
});

test('a trusted provider email counts as verified', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    return json(res, 200, { sub: '1', email: 'a@example.com', name: 'A' });
  });
  try {
    const result = await exchange(
      {
        alias: 'facebook',
        kind: 'oidc',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        userinfoUrl: `${base}/userinfo`,
        emailVerification: 'trusted',
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.equal(result.identity.email, 'a@example.com');
  } finally {
    server.close();
  }
});

test('GitHub uses the address Keycloak will report, verified', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    if (req.url === '/user') return json(res, 200, { id: 42, login: 'ada', name: 'Ada Lovelace' });
    if (req.url === '/emails') {
      return json(res, 200, [
        { email: 'public@example.com', primary: false, verified: true },
        { email: 'ada@example.com', primary: true, verified: true },
      ]);
    }
    json(res, 404, {});
  });
  try {
    const provider = {
      alias: 'github',
      kind: 'github',
      clientId: 'id',
      clientSecret: 'secret',
      tokenUrl: `${base}/token`,
      profileUrl: `${base}/user`,
      emailsUrl: `${base}/emails`,
    };
    const result = await exchange(provider, { code: 'code', redirectUri: 'https://talos-cloud.local/' });
    assert.deepEqual(result.identity, {
      provider: 'github',
      sub: '42',
      email: 'ada@example.com',
      emailVerified: true,
      name: 'Ada Lovelace',
    });
  } finally {
    server.close();
  }
});

test('GitHub refuses a profile address that is not verified in the list', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    if (req.url === '/user') {
      return json(res, 200, { id: 42, login: 'ada', email: 'public@example.com' });
    }
    if (req.url === '/emails') {
      return json(res, 200, [
        { email: 'ada@example.com', primary: true, verified: true },
        { email: 'public@example.com', primary: false, verified: false },
      ]);
    }
    json(res, 404, {});
  });
  try {
    const result = await exchange(
      {
        alias: 'github',
        kind: 'github',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        profileUrl: `${base}/user`,
        emailsUrl: `${base}/emails`,
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result, { error: 'provider_unverified' });
  } finally {
    server.close();
  }
});

test('GitHub refuses an unverified primary address', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    if (req.url === '/user') return json(res, 200, { id: 42, login: 'ada' });
    if (req.url === '/emails') {
      return json(res, 200, [{ email: 'ada@example.com', primary: true, verified: false }]);
    }
    json(res, 404, {});
  });
  try {
    const result = await exchange(
      {
        alias: 'github',
        kind: 'github',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        profileUrl: `${base}/user`,
        emailsUrl: `${base}/emails`,
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result, { error: 'provider_unverified' });
  } finally {
    server.close();
  }
});

test('Bitbucket uses its account_id subject and first-listed confirmed address', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    if (req.url === '/user') {
      return json(res, 200, {
        uuid: '{account-uuid}',
        account_id: 'account-123',
        display_name: 'Ada Lovelace',
      });
    }
    if (req.url === '/emails') {
      return json(res, 200, {
        values: [
          { type: 'email', email: 'first@example.com', is_primary: false, is_confirmed: true },
          { type: 'email', email: 'primary@example.com', is_primary: true, is_confirmed: true },
        ],
      });
    }
    json(res, 404, {});
  });
  try {
    const result = await exchange(
      {
        alias: 'bitbucket',
        kind: 'bitbucket',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        profileUrl: `${base}/user`,
        emailsUrl: `${base}/emails`,
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result.identity, {
      provider: 'bitbucket',
      sub: 'account-123',
      email: 'first@example.com',
      emailVerified: true,
      name: 'Ada Lovelace',
    });
  } finally {
    server.close();
  }
});

test('Bitbucket refuses an unconfirmed first-listed address', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    if (req.url === '/user') return json(res, 200, { account_id: 'account-123' });
    if (req.url === '/emails') {
      return json(res, 200, {
        values: [
          { type: 'email', email: 'first@example.com', is_primary: false, is_confirmed: false },
          { type: 'email', email: 'second@example.com', is_primary: true, is_confirmed: true },
        ],
      });
    }
    json(res, 404, {});
  });
  try {
    const result = await exchange(
      {
        alias: 'bitbucket',
        kind: 'bitbucket',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        profileUrl: `${base}/user`,
        emailsUrl: `${base}/emails`,
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result, { error: 'provider_unverified' });
  } finally {
    server.close();
  }
});

test('an overlong provider subject is refused, never shortened', async () => {
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token' });
    return json(res, 200, { sub: 's'.repeat(300), email: 'ada@example.com', email_verified: true });
  });
  try {
    const result = await exchange(
      {
        alias: 'google',
        kind: 'oidc',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        userinfoUrl: `${base}/userinfo`,
        emailVerification: 'claim',
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result, { error: 'provider' });
  } finally {
    server.close();
  }
});

test('a provider token refusal is a provider error', async () => {
  const { server, base } = await listen((req, res) => json(res, 400, { error: 'invalid_grant' }));
  try {
    const result = await exchange(
      {
        alias: 'google',
        kind: 'oidc',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        userinfoUrl: `${base}/userinfo`,
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/' },
    );
    assert.deepEqual(result, { error: 'provider' });
  } finally {
    server.close();
  }
});

test('an unsupported provider cannot be exchanged', async () => {
  const result = await exchange(
    { alias: 'twitter', kind: 'unsupported', clientId: 'id', clientSecret: 'secret' },
    { code: 'code', redirectUri: 'https://talos-cloud.local/' },
  );
  assert.deepEqual(result, { error: 'provider' });
});

test('a form_post provider gets a SameSite=None state cookie, others Lax', () => {
  const apple = stateCookie({ responseMode: 'form_post' }, 'sealed', 600);
  assert.match(apple, /^talos-cloud_signup_state=sealed; Path=\/signup\/oidc; /);
  assert.match(apple, /SameSite=None/);
  assert.match(apple, /HttpOnly; Secure/);
  assert.match(stateCookie({}, 'sealed', 600), /SameSite=Lax/);
});

test('Stack Overflow needs its key and carries it in the catalogue', () => {
  const base = {
    TALOS_CLOUD_ENV: 'staging',
    SOCIAL_STACKOVERFLOW_CLIENT_ID: 'so-id',
    SOCIAL_STACKOVERFLOW_CLIENT_SECRET: 'so-secret',
  };
  assert.equal(renderCatalog(base).providers.stackoverflow, undefined);
  const catalog = renderCatalog({ ...base, SOCIAL_STACKOVERFLOW_KEY: 'so-key' });
  assert.equal(catalog.providers.stackoverflow.key, 'so-key');
});

test('providers that need HTTP Basic client auth are marked so', () => {
  const catalog = renderCatalog({
    TALOS_CLOUD_ENV: 'staging',
    SOCIAL_BITBUCKET_CLIENT_ID: 'bb-id',
    SOCIAL_BITBUCKET_CLIENT_SECRET: 'bb-secret',
    SOCIAL_GITHUB_CLIENT_ID: 'gh-id',
    SOCIAL_GITHUB_CLIENT_SECRET: 'gh-secret',
  });
  assert.equal(catalog.providers.bitbucket.clientAuth, 'basic');
  assert.equal(catalog.providers.github.clientAuth, 'body');
});

test('the exchange sends client credentials where the provider expects them', async () => {
  const seen = [];
  const { server, base } = await listen((req, res) => {
    const chunks = [];
    req.on('data', (chunk) => chunks.push(chunk));
    req.on('end', () => {
      if (req.url === '/token') {
        seen.push({
          authorization: req.headers.authorization || '',
          body: Buffer.concat(chunks).toString('utf8'),
        });
        return json(res, 200, { access_token: 'token' });
      }
      if (req.url === '/emails') return json(res, 200, []);
      return json(res, 200, { id: 7, login: 'ada', name: 'Ada', email: 'ada@example.com' });
    });
  });
  try {
    const provider = {
      alias: 'bitbucket',
      kind: 'bitbucket',
      clientId: 'bb-id',
      clientSecret: 'bb-secret',
      clientAuth: 'basic',
      tokenUrl: `${base}/token`,
      profileUrl: `${base}/user`,
      emailsUrl: `${base}/emails`,
    };
    await exchange(provider, { code: 'code', redirectUri: 'https://talos-cloud.local/cb' });
    assert.equal(
      seen[0].authorization,
      `Basic ${Buffer.from('bb-id:bb-secret').toString('base64')}`,
    );
    assert.ok(!seen[0].body.includes('client_secret'));

    await exchange(
      { ...provider, alias: 'github', kind: 'oidc', clientAuth: 'body', userinfoUrl: `${base}/user` },
      { code: 'code', redirectUri: 'https://talos-cloud.local/cb' },
    );
    assert.ok(seen[1].body.includes('client_id=bb-id'));
    assert.ok(seen[1].body.includes('client_secret=bb-secret'));
    assert.equal(seen[1].authorization, '');
  } finally {
    server.close();
  }
});

test('an id_token is verified against the provider keys and claims', async () => {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  const other = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  const jwk = { ...publicKey.export({ format: 'jwk' }), kid: 'k1', alg: 'RS256', use: 'sig' };

  function token(payload, key = privateKey) {
    const header = Buffer.from(JSON.stringify({ alg: 'RS256', kid: 'k1' })).toString('base64url');
    const body = Buffer.from(JSON.stringify(payload)).toString('base64url');
    const signature = crypto
      .sign('RSA-SHA256', Buffer.from(`${header}.${body}`), key)
      .toString('base64url');
    return `${header}.${body}.${signature}`;
  }

  function claims(overrides = {}) {
    return {
      sub: 'apple-sub',
      email: 'ada@example.com',
      email_verified: true,
      name: 'Ada Lovelace',
      iss: 'https://appleid.apple.com',
      aud: 'apple-client',
      nonce: 'the-nonce',
      exp: Math.floor(Date.now() / 1000) + 300,
      ...overrides,
    };
  }

  let current = token(claims());
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'token', id_token: current });
    if (req.url === '/certs') return json(res, 200, { keys: [jwk] });
    json(res, 404, {});
  });
  const provider = {
    alias: 'apple',
    kind: 'oidc',
    clientId: 'apple-client',
    clientSecret: 'secret',
    tokenUrl: `${base}/token`,
    jwksUrl: `${base}/certs`,
    issuer: 'https://appleid.apple.com',
    emailVerification: 'claim',
  };
  try {
    const valid = await exchange(provider, {
      code: 'code',
      redirectUri: 'https://talos-cloud.local/cb',
      nonce: 'the-nonce',
    });
    assert.deepEqual(valid.identity, {
      provider: 'apple',
      sub: 'apple-sub',
      email: 'ada@example.com',
      emailVerified: true,
      name: 'Ada Lovelace',
    });

    for (const [label, forged] of [
      ['bad signature', token(claims(), other.privateKey)],
      ['wrong issuer', token(claims({ iss: 'https://evil.example' }))],
      ['wrong audience', token(claims({ aud: 'someone-else' }))],
      ['expired', token(claims({ exp: Math.floor(Date.now() / 1000) - 5 }))],
      ['missing exp', token(claims({ exp: undefined }))],
      ['wrong nonce', token(claims({ nonce: 'another-nonce' }))],
      ['missing nonce', token(claims({ nonce: undefined }))],
    ]) {
      current = forged;
      const result = await exchange(provider, {
        code: 'code',
        redirectUri: 'https://talos-cloud.local/cb',
        nonce: 'the-nonce',
      });
      assert.deepEqual(result, { error: 'provider' }, `${label} must be refused`);
    }
    // A token presented without a nonce to bind it is refused too.
    current = token(claims());
    const unbound = await exchange(provider, {
      code: 'code',
      redirectUri: 'https://talos-cloud.local/cb',
    });
    assert.deepEqual(unbound, { error: 'provider' });
  } finally {
    server.close();
  }
});

test('providers without an email are not offered for sign-up, but work locally', () => {
  const catalog = renderCatalog({
    TALOS_CLOUD_ENV: 'staging',
    SOCIAL_GOOGLE_CLIENT_ID: 'g-id',
    SOCIAL_GOOGLE_CLIENT_SECRET: 'g-secret',
    SOCIAL_INSTAGRAM_CLIENT_ID: 'i-id',
    SOCIAL_INSTAGRAM_CLIENT_SECRET: 'i-secret',
    SOCIAL_STACKOVERFLOW_CLIENT_ID: 's-id',
    SOCIAL_STACKOVERFLOW_CLIENT_SECRET: 's-secret',
    SOCIAL_STACKOVERFLOW_KEY: 's-key',
  });
  assert.equal(catalog.providers.instagram.signup, false);
  assert.equal(catalog.providers.stackoverflow.signup, false);
  assert.deepEqual(
    providersForPage(catalog).map((provider) => provider.alias),
    ['google'],
  );
  const local = renderCatalog({ TALOS_CLOUD_ENV: 'local', TALOS_CLOUD_ISSUER: 'https://auth.talos-cloud.local/realms/talos-cloud' }, 'stub');
  assert.equal(providersForPage(local).length, PROVIDERS.length);
  assert.ok(providersForPage(local).some((provider) => provider.alias === 'instagram'));
});

test('the Facebook profile fetch carries the token in a header, not the URL', async () => {
  const seen = [];
  const { server, base } = await listen((req, res) => {
    if (req.url === '/token') return json(res, 200, { access_token: 'secret-token' });
    if (req.url.startsWith('/me')) {
      seen.push({ url: req.url, authorization: req.headers.authorization || '' });
      return json(res, 200, { id: 'fb-1', name: 'Ada', email: 'ada@example.com' });
    }
    json(res, 404, {});
  });
  try {
    const result = await exchange(
      {
        alias: 'facebook',
        kind: 'facebook',
        clientId: 'id',
        clientSecret: 'secret',
        tokenUrl: `${base}/token`,
        profileUrl: `${base}/me?fields=id,name,email`,
        emailVerification: 'trusted',
      },
      { code: 'code', redirectUri: 'https://talos-cloud.local/cb' },
    );
    assert.equal(result.identity.email, 'ada@example.com');
    assert.equal(seen[0].url, '/me?fields=id,name,email');
    assert.equal(seen[0].authorization, 'Bearer secret-token');
  } finally {
    server.close();
  }
});

test('a provider that cannot sign up is refused before any exchange', async () => {
  let called = false;
  const fetchImpl = async () => {
    called = true;
    throw new Error('must not be called');
  };
  const result = await exchange(
    { alias: 'instagram', kind: 'instagram', clientId: 'id', clientSecret: 'secret', signup: false },
    { code: 'code', redirectUri: 'https://talos-cloud.local/cb', fetchImpl },
  );
  assert.deepEqual(result, { error: 'provider' });
  assert.equal(called, false);
});
