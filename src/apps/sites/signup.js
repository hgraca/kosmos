// Creates a person's account from the portal's sign-up form.
//
// The form is static and the server is the authority: the login a person chooses
// is also their hostname, so it is validated before anything exists. The account
// is created through Keycloak's admin API with the `signup` client's service
// account — the provider's own registration page cannot join a group, and cannot
// refuse a name that would shadow a platform host.

// Hosts the platform already answers on, plus names the forge and the seed
// reserve. A person's login becomes `<login>.kosmos.local`, so these are taken.
const RESERVED_HOSTS = new Set([
  'kosmos',
  'www',
  'auth',
  'git',
  'garage',
  's3',
  'traefik',
  'traefik-fallback',
  'mailpit',
  'signup',
  'login',
  'logout',
  'admin',
  'api',
  'sso',
  'seed-bootstrap',
  'kosmos-ops',
  'kosmos-admin',
]);

// Lowercase, starts with a letter, ends with one, dashes inside only: a DNS label
// and a Keycloak login at once.
const USERNAME = /^[a-z][a-z0-9-]{1,28}[a-z0-9]$/;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const PASSWORD_MIN = 8;
const PASSWORD_MAX = 200;
const NAME_MAX = 80;

// Every group, page by page: the organisation that owns a hostname may sit past
// the first page, and reading only that page would hand the name away.
const GROUP_PAGE = 100;

async function allGroups(base, admin, fetchImpl) {
  const all = [];
  for (let first = 0; ; first += GROUP_PAGE) {
    const page = await fetchImpl(
      `${base}/groups?briefRepresentation=true&first=${first}&max=${GROUP_PAGE}`,
      { headers: admin },
    )
      .then((response) => response.json())
      .catch(() => null);
    if (!Array.isArray(page)) return null;
    all.push(...page);
    if (page.length < GROUP_PAGE) return all;
  }
}

// The seed's rule for a hostname, so a group and a login meet on the same string.
function slugify(value) {
  return String(value || '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

const GROUP = 'kosmos-users';
const REALM = 'kosmos';

// The issuer ends in `/realms/<name>`; the admin API sits beside it, not under it.
function adminBase(issuer) {
  return String(issuer).replace(/\/realms\/[^/]+$/, '');
}

/**
 * Checks what a person typed. Returns either `{ error }` — the code the page
 * shows — or `{ values }`, normalised for the account it describes.
 *
 * @param {{username?: string, email?: string, name?: string, password?: string}} input
 */
function validateSignup(input) {
  const username = String(input.username || '').trim().toLowerCase();
  const email = String(input.email || '').trim().toLowerCase();
  const name = String(input.name || '').trim();
  const password = String(input.password || '');

  if (!USERNAME.test(username) || RESERVED_HOSTS.has(username)) return { error: 'username' };
  // Every account owns `<login>-org` in the forge, which shares one namespace
  // with users: a login ending that way is someone else's organisation.
  if (username.endsWith('-org')) return { error: 'username' };
  if (!EMAIL.test(email) || email.length > 254) return { error: 'email' };
  if (!name || name.length > NAME_MAX) return { error: 'name' };
  if (password.length < PASSWORD_MIN || password.length > PASSWORD_MAX) return { error: 'password' };

  return { values: { username, email, name, password } };
}

/**
 * Creates the Keycloak account the values describe and joins it to the members'
 * group. Never throws: the caller answers the form either way.
 *
 * @param {{issuer: string, clientId: string, clientSecret: string, fetchImpl?: typeof fetch}} config
 * @param {{username: string, email: string, name: string, password: string}} values
 */
async function createAccount(config, values) {
  const { issuer, clientId, clientSecret, fetchImpl = fetch } = config;
  if (!clientId || !clientSecret) return { error: 'unavailable' };

  const token = await fetchImpl(`${issuer}/protocol/openid-connect/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'client_credentials',
      client_id: clientId,
      client_secret: clientSecret,
    }),
  })
    .then((response) => response.json())
    .catch(() => ({}));
  if (!token.access_token) {
    console.error('[signup] could not obtain an admin token');
    return { error: 'unavailable' };
  }

  const admin = {
    authorization: `Bearer ${token.access_token}`,
    'content-type': 'application/json',
  };
  const base = `${adminBase(issuer)}/admin/realms/${REALM}`;
  const users = `${base}/users`;

  // An organisation's hostname comes from its `<name>-admins` group, reduced to a
  // slug — the seed's rule, so the comparison is made on the hostname rather than
  // on the group's spelling. A personal site claims the host first, so the name is
  // refused before it exists; a failed lookup refuses too, never guesses.
  const groups = await allGroups(base, admin, fetchImpl);
  if (!groups) {
    console.error('[signup] could not read the realm\'s groups');
    return { error: 'unavailable' };
  }
  const owned = groups.some((group) => {
    const name = String((group && group.name) || '');
    return name.endsWith('-admins') && slugify(name.slice(0, -'-admins'.length)) === values.username;
  });
  if (owned) return { error: 'username' };

  let created;
  try {
    created = await fetchImpl(users, {
      method: 'POST',
      headers: admin,
      body: JSON.stringify({
        username: values.username,
        email: values.email,
        firstName: values.name,
        // Created switched off: the seeder provisions every enabled account, and
        // it must not find this one before its membership exists.
        enabled: false,
        // There is no mail path: an unverified address would lock the account
        // out of every application that asks the provider.
        emailVerified: true,
        credentials: [{ type: 'password', value: values.password, temporary: false }],
      }),
    });
  } catch (error) {
    console.error('[signup] the identity provider is unreachable:', error.message);
    return { error: 'unavailable' };
  }

  if (created.status === 409) return { error: 'taken' };
  if (created.status >= 300) {
    console.error('[signup] creating the account returned', created.status);
    return { error: 'unavailable' };
  }

  const id = await accountId(created, users, admin, values.username, fetchImpl);
  if (!id) {
    console.error('[signup] the account was created but cannot be found');
    return { error: 'unavailable' };
  }

  if (!(await joinGroup(id, base, admin, fetchImpl))) {
    // The account would sit outside the members group with nobody to repair it,
    // and the person's retry would be answered "taken". Undo, and let them retry.
    await fetchImpl(`${users}/${id}`, { method: 'DELETE', headers: admin }).catch(() => {});
    return { error: 'unavailable' };
  }

  // Membership is in place, so the account may now exist for everyone else.
  const enabled = await fetchImpl(`${users}/${id}`, {
    method: 'PUT',
    headers: admin,
    body: JSON.stringify({ enabled: true }),
  }).catch(() => null);
  if (!enabled || enabled.status >= 300) {
    console.error('[signup] the account could not be switched on');
    await fetchImpl(`${users}/${id}`, { method: 'DELETE', headers: admin }).catch(() => {});
    return { error: 'unavailable' };
  }
  return { ok: true, username: values.username };
}

async function accountId(created, users, admin, username, fetchImpl) {
  const location = created.headers && created.headers.get ? created.headers.get('location') : '';
  if (location) return location.split('/').pop();
  const found = await fetchImpl(`${users}?username=${encodeURIComponent(username)}&exact=true`, {
    headers: admin,
  })
    .then((response) => response.json())
    .catch(() => null);
  return Array.isArray(found) && found[0] ? found[0].id : null;
}

// Membership goes through the user/groups sub-resource: a `groups` field on the
// user itself is read-only and silently ignored.
async function joinGroup(id, base, admin, fetchImpl) {
  const groups = await fetchImpl(`${base}/groups?search=${GROUP}&exact=true`, { headers: admin })
    .then((response) => response.json())
    .catch(() => null);
  const group = Array.isArray(groups) ? groups.find((entry) => entry.name === GROUP) : null;
  if (!group) {
    console.error(`[signup] ${GROUP} is missing from the realm; the account is not a member`);
    return false;
  }
  const joined = await fetchImpl(`${base}/users/${id}/groups/${group.id}`, {
    method: 'PUT',
    headers: admin,
  }).catch((error) => {
    console.error('[signup] could not join the members group:', error.message);
    return null;
  });
  return Boolean(joined) && joined.status < 300;
}

module.exports = { validateSignup, createAccount, RESERVED_HOSTS, USERNAME, PASSWORD_MIN };
