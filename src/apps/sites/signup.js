// Creates a person's account from the portal's sign-up form.
//
// The form asks for a name and a password. The address is *ours* to give: it is
// generated from the name, and it is what the person signs in with. The local
// part becomes the forge username and the site's hostname, so it is checked
// against what the platform already answers on before it is used.

// Hosts the platform already answers on, plus names the forge and the seed
// reserve. The site's hostname is the local part of the address, so these are
// taken.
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

// The address is an address; its local part is a licence to say who you are, so
// it has to stay an address and nothing else.
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
// A forge username: the local part, dots and dashes allowed, no `@`.
const USERNAME = /^[a-z0-9][a-z0-9._-]*[a-z0-9]$/;
const PASSWORD_MIN = 8;
const PASSWORD_MAX = 200;
const NAME_MAX = 80;
// `aaaa.b.c.dddd.<n>` stops somewhere: an address nobody wants is not worth a
// scan of the whole realm.
const SUFFIX_LIMIT = 50;

const GROUP = 'kosmos-users';
const REALM = 'kosmos';

// The seed's rule for a hostname, so a group and an address meet on one string.
function slug(value) {
  return String(value || '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

function words(name) {
  return String(name || '')
    .trim()
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean)
    .map((word) => word.replace(/[^a-z0-9]/g, ''));
}

// The addresses this name may have, in order: `first.last`, then the middle
// initials from the right one at a time, then the whole thing numbered.
function* addresses(name) {
  const parts = words(name);
  if (parts.length < 2 || parts.some((part) => !part)) return;
  const first = parts[0];
  const last = parts[parts.length - 1];
  // A middle name contributes its initial, never the name: `aaaa.c.dddd`.
  const middles = parts.slice(1, -1).map((part) => part[0]);

  yield [first, last];
  for (let taken = 1; taken <= middles.length; taken += 1) {
    yield [first, ...middles.slice(-taken), last];
  }
  const base = [first, ...middles, last].join('.');
  for (let suffix = 1; suffix <= SUFFIX_LIMIT; suffix += 1) {
    yield `${base}.${suffix}`;
  }
}

/**
 * The first address this name may take, asking `isTaken` about each candidate in
 * turn. Never throws: the caller answers the request either way.
 *
 * @param {string} name
 * @param {string} domain
 * @param {(email: string) => Promise<boolean>} isTaken
 */
async function suggestEmail(name, domain, isTaken) {
  const parts = words(name);
  if (parts.length < 2 || parts.some((part) => !part)) return { error: 'name' };
  if (!HOSTNAME_OK(slug(parts[0]))) return { error: 'name' };

  for (const local of addresses(name)) {
    const candidate = Array.isArray(local) ? local.join('.') : local;
    const host = slug(candidate);
    if (!HOSTNAME_OK(host) || RESERVED_HOSTS.has(host) || host.endsWith('-org')) continue;
    const email = `${candidate}@${domain}`;
    if (!(await isTaken(email))) return { email };
  }
  return { error: 'exhausted' };
}

// What a site may answer on: a DNS label, and not one the forge reserves.
function HOSTNAME_OK(host) {
  return /^[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$/.test(host);
}

/**
 * Checks what a person typed. The address must be one this platform gives out,
 * and its local part must be something the platform can answer on.
 *
 * @param {{name?: string, email?: string, password?: string}} input
 * @param {string} domain
 */
function validateSignup(input, domain) {
  const name = String(input.name || '').trim();
  const email = String(input.email || '').trim().toLowerCase();
  const password = String(input.password || '');

  if (!name || name.length > NAME_MAX) return { error: 'name' };
  if (!EMAIL.test(email) || email.length > 254) return { error: 'email' };

  const at = email.lastIndexOf('@');
  const local = email.slice(0, at);
  const addressDomain = email.slice(at + 1);
  if (addressDomain !== domain) return { error: 'email' };

  const host = slug(local);
  if (!HOSTNAME_OK(host) || RESERVED_HOSTS.has(host) || host.endsWith('-org')) {
    return { error: 'email' };
  }
  if (password.length < PASSWORD_MIN || password.length > PASSWORD_MAX) {
    return { error: 'password' };
  }

  return { values: { name, email, password } };
}

/**
 * The addresses a realm already knows, by asking the provider.
 *
 * @param {{issuer: string, clientId: string, clientSecret: string, fetchImpl?: typeof fetch}} config
 */
async function adminToken({ issuer, clientId, clientSecret, fetchImpl = fetch }) {
  if (!clientId || !clientSecret) return null;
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
  return token.access_token || null;
}

function adminBase(issuer) {
  return String(issuer).replace(/\/realms\/[^/]+$/, '');
}

async function isEmailTaken(config, email) {
  const { issuer, fetchImpl = fetch } = config;
  const token = await adminToken(config);
  if (!token) throw new Error('no admin token');
  const found = await fetchImpl(
    `${adminBase(issuer)}/admin/realms/${REALM}/users?username=${encodeURIComponent(email)}&exact=true`,
    { headers: { authorization: `Bearer ${token}` } },
  )
    .then((response) => response.json())
    .catch(() => null);
  if (!Array.isArray(found)) throw new Error('could not read the realm');
  return found.length > 0;
}

/**
 * Creates the Keycloak account the values describe and joins it to the members'
 * group. Never throws: the caller answers the form either way.
 *
 * @param {{issuer: string, clientId: string, clientSecret: string, fetchImpl?: typeof fetch}} config
 * @param {{name: string, email: string, password: string}} values
 */
async function createAccount(config, values) {
  const { issuer, fetchImpl = fetch } = config;
  const accessToken = await adminToken(config);
  if (!accessToken) {
    console.error('[signup] could not obtain an admin token');
    return { error: 'unavailable' };
  }

  const admin = {
    authorization: `Bearer ${accessToken}`,
    'content-type': 'application/json',
  };
  const base = `${adminBase(issuer)}/admin/realms/${REALM}`;
  const users = `${base}/users`;
  const localPart = values.email.slice(0, values.email.lastIndexOf('@'));
  const host = slug(localPart);

  // An organisation's hostname comes from its `<name>-admins` group, reduced to a
  // slug — the seed's rule. A personal site claims the host first, so the name is
  // refused before it exists; a failed lookup refuses too, never guesses.
  const groups = await allGroups(base, admin, fetchImpl);
  if (!groups) {
    console.error('[signup] could not read the realm\'s groups');
    return { error: 'unavailable' };
  }
  const owned = groups.some((group) => {
    const groupName = String((group && group.name) || '');
    return groupName.endsWith('-admins') && slug(groupName.slice(0, -'-admins'.length)) === host;
  });
  if (owned) return { error: 'email' };

  let created;
  try {
    created = await fetchImpl(users, {
      method: 'POST',
      headers: admin,
      body: JSON.stringify({
        // The address is the login; the forge takes its local part.
        username: values.email,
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

  const id = await accountId(created, users, admin, values.email, fetchImpl);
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
  return { ok: true, email: values.email };
}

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

module.exports = {
  validateSignup,
  suggestEmail,
  createAccount,
  isEmailTaken,
  slug,
  RESERVED_HOSTS,
  USERNAME,
  HOSTNAME_OK,
  PASSWORD_MIN,
};
