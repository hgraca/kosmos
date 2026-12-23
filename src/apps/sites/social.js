// External identity providers: the one catalogue the portal exchanges a sign-up
// with, and that the seeder turns into Keycloak identity providers for sign-in.
//
// The portal runs the external code exchange itself when a person signs up —
// that proves the address and its owner — and Keycloak brokers the same
// provider when they sign in. The catalogue lives here; `renderCatalog` turns it
// into the JSON the portal reads from env, and the seeder reads the same JSON.
const crypto = require('node:crypto');
const { isEmail, NAME_MAX } = require('./signup');

const IDENTITY_TTL = 1200;

// The twelve Keycloak 26.8.2 social providers, plus Apple and a generic OIDC
// provider. `providerId` is the Keycloak factory id; the alias is the name the
// portal URL and the Keycloak identity provider share.
const PROVIDERS = [
  {
    alias: 'google',
    label: 'Google',
    kind: 'oidc',
    authorizeUrl: 'https://accounts.google.com/o/oauth2/v2/auth',
    tokenUrl: 'https://oauth2.googleapis.com/token',
    userinfoUrl: 'https://openidconnect.googleapis.com/v1/userinfo',
    scope: 'openid profile email',
    emailVerification: 'claim',
  },
  {
    alias: 'microsoft',
    label: 'Microsoft',
    kind: 'oidc',
    authorizeUrl: 'https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize',
    tokenUrl: 'https://login.microsoftonline.com/consumers/oauth2/v2.0/token',
    userinfoUrl: 'https://graph.microsoft.com/oidc/userinfo',
    scope: 'openid profile email',
    emailVerification: 'trusted',
  },
  {
    alias: 'apple',
    label: 'Apple',
    kind: 'oidc',
    providerId: 'oidc',
    authorizeUrl: 'https://appleid.apple.com/auth/authorize',
    tokenUrl: 'https://appleid.apple.com/auth/token',
    jwksUrl: 'https://appleid.apple.com/auth/keys',
    issuer: 'https://appleid.apple.com',
    scope: 'name email',
    responseMode: 'form_post',
    emailVerification: 'claim',
  },
  {
    alias: 'gitlab',
    label: 'GitLab',
    kind: 'oidc',
    authorizeUrl: 'https://gitlab.com/oauth/authorize',
    tokenUrl: 'https://gitlab.com/oauth/token',
    userinfoUrl: 'https://gitlab.com/oauth/userinfo',
    scope: 'openid profile email',
    emailVerification: 'trusted',
  },
  {
    alias: 'linkedin',
    label: 'LinkedIn',
    kind: 'oidc',
    authorizeUrl: 'https://www.linkedin.com/oauth/v2/authorization',
    tokenUrl: 'https://www.linkedin.com/oauth/v2/accessToken',
    userinfoUrl: 'https://api.linkedin.com/v2/userinfo',
    scope: 'openid profile email',
    emailVerification: 'claim',
  },
  {
    alias: 'paypal',
    label: 'PayPal',
    kind: 'oidc',
    authorizeUrl: 'https://www.paypal.com/signin/authorize',
    tokenUrl: 'https://api.paypal.com/v1/identity/openidconnect/tokenservice',
    userinfoUrl: 'https://api.paypal.com/v1/oauth2/token/userinfo?schema=openid',
    scope: 'openid profile email',
    emailVerification: 'claim',
    clientAuth: 'basic',
  },
  {
    alias: 'github',
    label: 'GitHub',
    kind: 'github',
    authorizeUrl: 'https://github.com/login/oauth/authorize',
    tokenUrl: 'https://github.com/login/oauth/access_token',
    scope: 'read:user user:email',
    profileUrl: 'https://api.github.com/user',
    emailsUrl: 'https://api.github.com/user/emails',
  },
  {
    alias: 'bitbucket',
    label: 'Bitbucket',
    kind: 'bitbucket',
    authorizeUrl: 'https://bitbucket.org/site/oauth2/authorize',
    tokenUrl: 'https://bitbucket.org/site/oauth2/access_token',
    scope: 'account email',
    clientAuth: 'basic',
    profileUrl: 'https://api.bitbucket.org/2.0/user',
    emailsUrl: 'https://api.bitbucket.org/2.0/user/emails',
  },
  {
    alias: 'facebook',
    label: 'Facebook',
    kind: 'facebook',
    authorizeUrl: 'https://graph.facebook.com/oauth/authorize',
    tokenUrl: 'https://graph.facebook.com/oauth/access_token',
    scope: 'email',
    emailVerification: 'trusted',
    profileUrl: 'https://graph.facebook.com/me?fields=id,name,email',
  },
  {
    alias: 'instagram',
    label: 'Instagram',
    kind: 'instagram',
    authorizeUrl: 'https://api.instagram.com/oauth/authorize',
    tokenUrl: 'https://api.instagram.com/oauth/access_token',
    scope: 'user_profile',
    // Instagram's profile API shares no email, so it cannot prove a recovery
    // address for a sign-up.
    signup: false,
    profileUrl: 'https://graph.instagram.com/me?fields=id,username',
  },
  {
    alias: 'stackoverflow',
    label: 'Stack Overflow',
    kind: 'stackoverflow',
    authorizeUrl: 'https://stackexchange.com/oauth',
    tokenUrl: 'https://stackexchange.com/oauth/access_token',
    scope: '',
    requiresKey: true,
    signup: false,
    profileUrl: 'https://api.stackexchange.com/2.2/me?order=desc&sort=name&site=stackoverflow',
  },
  {
    alias: 'openshift',
    label: 'OpenShift',
    kind: 'openshift',
    providerId: 'openshift-v4',
    baseUrl: 'https://api.preview.openshift.com',
    authorizeUrl: '{base}/oauth/authorize',
    tokenUrl: '{base}/oauth/token',
    scope: 'user:info',
    signup: false,
    profileUrl: '{base}/apis/user.openshift.io/v1/users/~',
  },
  {
    // Keycloak brokers X through OAuth 1.0a, which the portal's OAuth 2 client
    // does not speak: it can be configured for sign-in, never for sign-up.
    alias: 'twitter',
    label: 'X',
    kind: 'unsupported',
    providerId: 'twitter',
  },
  {
    alias: 'oidc',
    label: 'OpenID Connect',
    kind: 'oidc',
    providerId: 'oidc',
    scope: 'openid profile email',
    emailVerification: 'claim',
  },
];

function envKey(alias, suffix) {
  return `SOCIAL_${alias.toUpperCase().replace(/[^A-Z0-9]/g, '_')}_${suffix}`;
}

function resolveTemplate(value, base) {
  const text = String(value || '');
  if (!base) return text;
  return text.replace('{base}', String(base).replace(/\/+$/, ''));
}

// The local stub every provider is pointed at: Keycloak in a second realm, so
// local development exercises the same OIDC exchange without real accounts.
function stubConfig(env, clientSecret) {
  let origin = `https://auth.${require('./hosts').DEFAULT_DOMAIN}`;
  try {
    origin = new URL(env.TALOS_CLOUD_ISSUER || '').origin;
  } catch {
    // An unset issuer keeps the platform's own identity host.
  }
  const issuer = `${origin}/realms/social-stub`;
  // The browser reaches the stub through the identity host; the token, userinfo
  // and key calls are server-to-server, so they use the Service inside the
  // cluster where no certificate has to be trusted.
  const service = 'http://keycloak:8080/realms/social-stub/protocol/openid-connect';
  return {
    realm: 'social-stub',
    clientId: 'talos-cloud-social',
    clientSecret,
    issuer,
    authorizeUrl: `${issuer}/protocol/openid-connect/auth`,
    tokenUrl: `${service}/token`,
    userinfoUrl: `${service}/userinfo`,
    jwksUrl: `${service}/certs`,
    users: [
      { email: 'social1@example.com', name: 'Social One', password: 'social1@example.com' },
      { email: 'social2@example.com', name: 'Social Two', password: 'social2@example.com' },
    ],
  };
}

function providerFromEnv(def, env) {
  const pick = (suffix, fallback = '') => String(env[envKey(def.alias, suffix)] || fallback);
  const clientId = pick('CLIENT_ID').trim();
  const clientSecret = pick('CLIENT_SECRET').trim();
  if (!clientId || !clientSecret) return null;

  const baseUrl = pick('BASE_URL', def.baseUrl || '').trim();
  const config = {
    alias: def.alias,
    label: pick('LABEL', def.label).trim() || def.label,
    kind: def.kind,
    providerId: def.providerId || def.alias,
    clientId,
    clientSecret,
    clientAuth: def.clientAuth || 'body',
    scope: pick('SCOPE', def.scope || '').trim(),
    emailVerification: def.emailVerification || 'api',
    signup: def.signup !== false,
  };
  if (def.requiresKey) {
    const key = pick('KEY').trim();
    if (!key) return null;
    config.key = key;
  }
  if (def.kind === 'unsupported') return config;

  config.authorizeUrl = pick('AUTHORIZE_URL', resolveTemplate(def.authorizeUrl, baseUrl)).trim();
  config.tokenUrl = pick('TOKEN_URL', resolveTemplate(def.tokenUrl, baseUrl)).trim();
  if (!config.authorizeUrl || !config.tokenUrl) return null;

  if (def.kind === 'oidc') {
    config.userinfoUrl = pick('USERINFO_URL', resolveTemplate(def.userinfoUrl, baseUrl)).trim();
    config.jwksUrl = pick('JWKS_URL', resolveTemplate(def.jwksUrl, baseUrl)).trim();
    config.issuer = pick('ISSUER', def.issuer || '').trim();
    if (!config.userinfoUrl && !config.jwksUrl) return null;
    if (def.responseMode) config.responseMode = def.responseMode;
  } else {
    if (def.signup !== false) {
      config.profileUrl = pick('PROFILE_URL', resolveTemplate(def.profileUrl, baseUrl)).trim();
      if (!config.profileUrl) return null;
    }
    if (def.emailsUrl) config.emailsUrl = resolveTemplate(def.emailsUrl, baseUrl);
    if (baseUrl) config.baseUrl = baseUrl;
  }
  return config;
}

/**
 * Renders the provider catalogue from the environment.
 *
 * Local points every provider at the stub IdP; every other environment takes
 * only the providers whose credentials are set, so an unset provider does not
 * exist rather than failing at the provider's door.
 */
function renderCatalog(env = process.env, stubSecret = '') {
  const stub = env.TALOS_CLOUD_ENV === 'local' ? stubConfig(env, String(stubSecret || '')) : null;
  const providers = {};
  for (const def of PROVIDERS) {
    if (stub) {
      providers[def.alias] = {
        alias: def.alias,
        label: def.label,
        kind: 'oidc',
        providerId: 'oidc',
        clientId: stub.clientId,
        clientSecret: stub.clientSecret,
        clientAuth: 'body',
        scope: 'openid profile email',
        emailVerification: 'claim',
        // The stub returns a verified address for every alias, so every button
        // is usable locally.
        signup: true,
        authorizeUrl: stub.authorizeUrl,
        tokenUrl: stub.tokenUrl,
        userinfoUrl: stub.userinfoUrl,
        jwksUrl: stub.jwksUrl,
        issuer: stub.issuer,
      };
      continue;
    }
    const config = providerFromEnv(def, env);
    if (config) providers[def.alias] = config;
  }
  const aliases = PROVIDERS.map((def) => def.alias);
  return stub ? { aliases, providers, stub } : { aliases, providers };
}

// The portal reads the rendered JSON back out of its environment. Only
// catalogue aliases with a client id and secret are accepted; anything else in
// the variable is ignored rather than turned into a redirect target.
function loadProviders(raw) {
  if (!raw) return { providers: {}, stub: null };
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { providers: {}, stub: null };
  }
  const providers = {};
  for (const def of PROVIDERS) {
    const config = parsed && parsed.providers ? parsed.providers[def.alias] : null;
    if (!config || typeof config !== 'object') continue;
    if (typeof config.clientId !== 'string' || !config.clientId) continue;
    if (typeof config.clientSecret !== 'string' || !config.clientSecret) continue;
    providers[def.alias] = { ...config, alias: def.alias, label: config.label || def.label };
  }
  const stub =
    parsed.stub && typeof parsed.stub === 'object' ? { ...parsed.stub } : null;
  return { providers, stub };
}

// What the sign-up page shows: the providers it can exchange a sign-up with.
function providersForPage(catalog) {
  const providers = (catalog && catalog.providers) || {};
  return PROVIDERS.filter((def) => {
    const config = providers[def.alias];
    return config && config.kind !== 'unsupported' && config.signup !== false;
  }).map((def) => ({
    alias: def.alias,
    label: providers[def.alias].label || def.label,
    href: `/signup/oidc/${encodeURIComponent(def.alias)}/start`,
  }));
}

function authorizeUrl(provider, { redirectUri, state, nonce }) {
  const target = new URL(provider.authorizeUrl);
  target.searchParams.set('response_type', 'code');
  target.searchParams.set('client_id', provider.clientId);
  target.searchParams.set('redirect_uri', redirectUri);
  target.searchParams.set('state', state);
  if (provider.scope) target.searchParams.set('scope', provider.scope);
  if (provider.responseMode) target.searchParams.set('response_mode', provider.responseMode);
  if (nonce && provider.kind === 'oidc') target.searchParams.set('nonce', nonce);
  return target.toString();
}

// The state cookie the start route sets and the callback reads. A provider
// answering with a cross-site POST (form_post) needs SameSite=None, or the
// browser withholds the cookie and the callback cannot check the state.
function stateCookie(provider, value, maxAge = 600) {
  const sameSite = provider && provider.responseMode === 'form_post' ? 'None' : 'Lax';
  return `talos_cloud_signup_state=${value}; Path=/signup/oidc; HttpOnly; Secure; SameSite=${sameSite}; Max-Age=${maxAge}`;
}

function cleanedName(value) {
  return String(value || '')
    .replace(/[\u0000-\u001f\u007f]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, NAME_MAX);
}

function cleanIdentity(provider, { sub, email, emailVerified, name }) {
  // Never shorten the subject: two accounts whose subjects share the stored
  // prefix would share one federated link.
  const id = String(sub || '').trim();
  const address = String(email || '').trim().toLowerCase();
  if (!id || id.length > 255) return { error: 'provider' };
  if (!isEmail(address)) return { error: 'provider_email' };
  if (!emailVerified) return { error: 'provider_unverified' };
  return {
    identity: {
      provider: provider.alias,
      sub: id,
      email: address,
      emailVerified: true,
      name: cleanedName(name),
    },
  };
}

async function readJsonish(response) {
  const text = await response.text();
  try {
    return JSON.parse(text);
  } catch {
    return Object.fromEntries(new URLSearchParams(text));
  }
}

async function fetchBody(url, init, fetchImpl) {
  const response = await fetchImpl(url, init);
  const body = await readJsonish(response);
  return { ok: response.ok, status: response.status, body };
}

// An id_token's claims, verified against the provider's published keys. Apple
// has no userinfo endpoint, so this is the only place its claims come from.
// The nonce binds the token to the authorization request this browser started.
async function verifiedIdToken(provider, idToken, fetchImpl, nonce) {
  const parts = String(idToken || '').split('.');
  if (parts.length !== 3 || !provider.jwksUrl || !nonce) return null;
  let header;
  let payload;
  try {
    header = JSON.parse(Buffer.from(parts[0], 'base64url').toString('utf8'));
    payload = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'));
  } catch {
    return null;
  }
  const keys = await fetchBody(provider.jwksUrl, {}, fetchImpl).catch(() => null);
  const jwk = keys && Array.isArray(keys.body.keys)
    ? keys.body.keys.find((key) => key.kid === header.kid)
    : null;
  if (!jwk) return null;
  const algorithm = jwk.kty === 'EC' ? 'SHA256' : `RSA-SHA${String(header.alg || 'RS256').slice(-3)}`;
  let verified = false;
  try {
    verified = crypto.verify(
      algorithm,
      Buffer.from(`${parts[0]}.${parts[1]}`),
      crypto.createPublicKey({ key: jwk, format: 'jwk' }),
      Buffer.from(parts[2], 'base64url'),
    );
  } catch {
    return null;
  }
  if (!verified) return null;
  const now = Math.floor(Date.now() / 1000);
  if (typeof payload.exp !== 'number' || payload.exp <= now) return null;
  if (provider.issuer && payload.iss !== provider.issuer) return null;
  const audience = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
  if (!audience.includes(provider.clientId)) return null;
  if (payload.nonce !== nonce) return null;
  return payload;
}

async function oidcIdentity(provider, token, fetchImpl, nonce) {
  let claims = null;
  if (provider.userinfoUrl) {
    const info = await fetchBody(
      provider.userinfoUrl,
      { headers: { authorization: `Bearer ${token.access_token}`, accept: 'application/json' } },
      fetchImpl,
    ).catch(() => null);
    if (info && info.ok) claims = info.body;
  }
  if (!claims && token.id_token) {
    claims = await verifiedIdToken(provider, token.id_token, fetchImpl, nonce);
  }
  if (!claims) return { error: 'provider' };
  const email = claims.email || claims.preferred_username || '';
  const name =
    claims.name || [claims.given_name, claims.family_name].filter(Boolean).join(' ');
  const emailVerified =
    provider.emailVerification === 'trusted'
      ? Boolean(email)
      : claims.email_verified === true || claims.email_verified === 'true';
  return cleanIdentity(provider, {
    sub: claims.sub,
    email,
    emailVerified,
    name,
  });
}

async function profileIdentity(provider, token, fetchImpl) {
  const bearer = { authorization: `Bearer ${token.access_token}`, accept: 'application/json' };
  switch (provider.kind) {
    case 'github': {
      const profile = await fetchBody(
        provider.profileUrl,
        {
          headers: {
            ...bearer,
            'user-agent': 'talos-cloud-portal',
            accept: 'application/vnd.github+json',
          },
        },
        fetchImpl,
      );
      if (!profile.ok) return { error: 'provider' };
      let list = [];
      if (provider.emailsUrl) {
        const emails = await fetchBody(
          provider.emailsUrl,
          {
            headers: {
              ...bearer,
              'user-agent': 'talos-cloud-portal',
              accept: 'application/vnd.github+json',
            },
          },
          fetchImpl,
        ).catch(() => null);
        if (emails && emails.ok && Array.isArray(emails.body)) list = emails.body;
      }
      // The email Keycloak's broker will report: the profile's own address when
      // it has one, otherwise the primary listed address. The portal accepts it
      // only when that same address is verified.
      const profileEmail = String(profile.body.email || '').trim().toLowerCase();
      const primary = list.find((entry) => entry.primary === true);
      const chosen = profileEmail || String((primary && primary.email) || '').trim().toLowerCase();
      const entry = list.find(
        (item) => String(item.email || '').trim().toLowerCase() === chosen,
      );
      return cleanIdentity(provider, {
        sub: profile.body.id,
        email: chosen,
        emailVerified: Boolean(chosen && entry && entry.verified === true),
        name: profile.body.name || profile.body.login,
      });
    }
    case 'bitbucket': {
      const profile = await fetchBody(provider.profileUrl, { headers: bearer }, fetchImpl);
      if (!profile.ok) return { error: 'provider' };
      let list = [];
      if (provider.emailsUrl) {
        const emails = await fetchBody(provider.emailsUrl, { headers: bearer }, fetchImpl).catch(
          () => null,
        );
        if (emails && emails.ok && Array.isArray(emails.body.values)) list = emails.body.values;
      }
      // Keycloak's Bitbucket broker takes the first listed address; the portal
      // accepts that same address only when it is confirmed.
      const first = list[0];
      const email = first && first.type === 'email' ? first.email : '';
      return cleanIdentity(provider, {
        sub: profile.body.account_id,
        email,
        emailVerified: Boolean(first && first.is_confirmed === true && email),
        name: profile.body.display_name || profile.body.username,
      });
    }
    case 'facebook': {
      // The bearer header, never the URL: outbound URLs end up in proxy logs.
      const profile = await fetchBody(
        provider.profileUrl,
        { headers: { ...bearer, accept: 'application/json' } },
        fetchImpl,
      );
      if (!profile.ok) return { error: 'provider' };
      return cleanIdentity(provider, {
        sub: profile.body.id,
        email: profile.body.email,
        emailVerified: provider.emailVerification === 'trusted' && Boolean(profile.body.email),
        name: profile.body.name,
      });
    }
    case 'instagram': {
      const profile = await fetchBody(
        provider.profileUrl,
        { headers: { ...bearer, accept: 'application/json' } },
        fetchImpl,
      );
      if (!profile.ok) return { error: 'provider' };
      return cleanIdentity(provider, {
        sub: profile.body.id,
        email: '',
        emailVerified: false,
        name: profile.body.username,
      });
    }
    case 'openshift': {
      const profile = await fetchBody(provider.profileUrl, { headers: bearer }, fetchImpl);
      if (!profile.ok) return { error: 'provider' };
      return cleanIdentity(provider, {
        sub: profile.body.metadata && profile.body.metadata.uid,
        email: '',
        emailVerified: false,
        name: profile.body.fullName,
      });
    }
    default:
      return { error: 'provider' };
  }
}

/**
 * Exchanges an authorization code for the provider's verified identity.
 *
 * Returns `{identity}` on success or `{error}` with a code the sign-up page can
 * explain: the provider failed, shared no address, or did not verify it.
 */
async function exchange(provider, { code, redirectUri, nonce, fetchImpl = fetch }) {
  if (!provider || provider.kind === 'unsupported' || provider.signup === false) {
    return { error: 'provider' };
  }
  let token;
  try {
    const form = new URLSearchParams({
      grant_type: 'authorization_code',
      code: String(code || ''),
      redirect_uri: redirectUri,
    });
    const headers = {
      'content-type': 'application/x-www-form-urlencoded',
      accept: 'application/json',
    };
    if (provider.clientAuth === 'basic') {
      const pair = `${provider.clientId}:${provider.clientSecret}`;
      headers.authorization = `Basic ${Buffer.from(pair).toString('base64')}`;
    } else {
      form.set('client_id', provider.clientId);
      form.set('client_secret', provider.clientSecret);
    }
    const response = await fetchImpl(provider.tokenUrl, {
      method: 'POST',
      headers,
      body: form,
    });
    token = await readJsonish(response);
    if (!response.ok || token.error || !token.access_token) return { error: 'provider' };
  } catch {
    return { error: 'provider' };
  }
  if (provider.kind === 'oidc') return oidcIdentity(provider, token, fetchImpl, nonce);
  return profileIdentity(provider, token, fetchImpl);
}

// A small signed, expiring value: the sign-up state and the verified external
// identity both cross a redirect in one, and neither may be edited in between.
function sealValue(key, payload, ttlSeconds = IDENTITY_TTL) {
  const exp = Math.floor(Date.now() / 1000) + ttlSeconds;
  const body = Buffer.from(JSON.stringify({ ...payload, exp }), 'utf8').toString('base64url');
  const mac = crypto
    .createHmac('sha256', String(key))
    .update(body)
    .digest('base64url');
  return `${body}.${mac}`;
}

function openValue(key, token) {
  const parts = String(token || '').split('.');
  if (parts.length !== 2) return null;
  const expected = crypto
    .createHmac('sha256', String(key))
    .update(parts[0])
    .digest('base64url');
  if (!sameText(parts[1], expected)) return null;
  let payload;
  try {
    payload = JSON.parse(Buffer.from(parts[0], 'base64url').toString('utf8'));
  } catch {
    return null;
  }
  if (!payload || typeof payload !== 'object') return null;
  if (typeof payload.exp !== 'number' || payload.exp <= Math.floor(Date.now() / 1000)) return null;
  return payload;
}

function sameText(offered, expected) {
  const a = Buffer.from(String(offered || ''));
  const b = Buffer.from(String(expected || ''));
  if (!a.length || a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

module.exports = {
  PROVIDERS,
  NAME_MAX,
  IDENTITY_TTL,
  renderCatalog,
  loadProviders,
  providersForPage,
  authorizeUrl,
  stateCookie,
  exchange,
  sealValue,
  openValue,
};
