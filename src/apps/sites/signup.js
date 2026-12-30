// Records a person's sign-up and the address they asked for.
//
// The portal administers nothing: it writes a *request* onto the volume it shares
// with the seeder, and the seeder creates the account with the credential it
// already holds. The file is the reservation, so two people cannot both claim one
// address, and what the person was shown is what they get — or a visible failure.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

// Hosts the platform already answers on, plus names the forge and the seed
// reserve, plus every environment's own host: a site answered on `demo`,
// `stg` or `qa` would collide with an environment's hostname or reserved QA
// instance. The site's hostname is the local part of the address, so these are
// taken.
const RESERVED_HOSTS = new Set([
  'talos-cloud',
  'www',
  'auth',
  'git',
  'garage',
  's3',
  'cloud',
  'argocd',
  'mail',
  'mail-admin',
  'office',
  'drawio',
  'routing',
  'signaling',
  'whiteboard',
  'garage-webui',
  'oauth2-proxy',
  'nextcloud',
  'traefik',
  'traefik-fallback',
  'smtp4dev',
  'signup',
  'deletions',
  'login',
  'logout',
  'admin',
  'api',
  'sso',
  'seed-bootstrap',
  'talos-cloud-ops',
  'talos-cloud-admin',
  'demo',
  'stg',
  'qa',
]);

const EMAIL =
  /^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$/;
// The realm carries the same floor (realm-attributes.sh); the two must agree.
const PASSWORD_MIN = 12;
const PASSWORD_MAX = 200;
const NAME_MAX = 80;
const SUFFIX_LIMIT = 50;

// One rule for every address that becomes a login, a header or an SMTP
// envelope: ASCII only, no angle brackets or control characters in the path.
function isEmail(value) {
  const address = String(value || '');
  return address.length <= 254 && EMAIL.test(address);
}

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

// What a site may answer on: a DNS label, and not one the forge reserves.
function HOSTNAME_OK(host) {
  return /^[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$/.test(host);
}

// The full rule for a personal site's host: a usable label that is neither a
// reserved platform host nor an organisation's `-org` namespace.
function SITE_HOST_OK(host) {
  return HOSTNAME_OK(host) && !RESERVED_HOSTS.has(host) && !host.endsWith('-org');
}

// The addresses this name may have, in order: `first.last`, then the middle
// initials from the right, then the whole thing numbered. One name is enough.
function* addresses(name) {
  const parts = words(name);
  if (!parts.length || parts.some((part) => !part)) return;
  const first = parts[0];
  if (parts.length === 1) {
    yield first;
    for (let suffix = 1; suffix <= SUFFIX_LIMIT; suffix += 1) {
      yield `${first}.${suffix}`;
    }
    return;
  }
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
 * The first address this name may take, given what is already held.
 *
 * @param {string} name
 * @param {string} domain
 * @param {{emails: Set<string>, orgs: Set<string>}} held
 */
function suggestEmail(name, domain, held) {
  const parts = words(name);
  if (!parts.length || parts.some((part) => !part)) return { error: 'name' };

  for (const local of addresses(name)) {
    const candidate = Array.isArray(local) ? local.join('.') : local;
    const host = slug(candidate);
    if (!SITE_HOST_OK(host)) continue;
    if (held.orgs.has(host)) continue;
    const email = `${candidate}@${domain}`;
    if (!held.emails.has(email)) return { email };
  }
  return { error: 'exhausted' };
}

// The person's own address, where a password reset is sent. It has to be one a
// mail server will accept, and it cannot be one of ours: the address Talos Cloud
// issues is the login, and mailing it would be mailing ourselves.
function recoveryProblem(recovery, domain) {
  const address = String(recovery || '').trim().toLowerCase();
  if (!isEmail(address)) return 'recovery';
  if (address.endsWith(`@${domain}`)) return 'recovery';
  return '';
}

/**
 * Checks what a person typed. The address must be one this platform gives out,
 * and its local part must be something the platform can answer on; the recovery
 * address is theirs, and must not be one of this platform's.
 *
 * @param {{name?: string, email?: string, recovery?: string, password?: string, terms?: boolean | string, identity?: {provider?: string, sub?: string, email?: string, emailVerified?: boolean} | null}} input
 * @param {string} domain
 */
// `taken` is the set of namespaces that already exist: the slug becomes the
// account's hostname and the lead of every bucket it owns, and two logins that
// reduce to one label would share one storage.
function validateSignup(input, domain, taken = new Set()) {
  const name = String(input.name || '').trim();
  const email = String(input.email || '').trim().toLowerCase();
  const recovery = String(input.recovery || '').trim().toLowerCase();
  const password = String(input.password || '');

  if (!name || name.length > NAME_MAX) return { error: 'name' };
  if (!isEmail(email)) return { error: 'email' };

  if (recoveryProblem(recovery, domain)) return { error: 'recovery' };

  const at = email.lastIndexOf('@');
  const local = email.slice(0, at);
  const addressDomain = email.slice(at + 1);
  if (addressDomain !== domain) return { error: 'email' };

  const host = slug(local);
  if (!SITE_HOST_OK(host)) {
    return { error: 'email' };
  }
  if (taken.has(host)) return { error: 'taken' };
  // The label leads the member's hostname, and a DNS label caps at 63.
  if (host.length > 58) return { error: 'email' };
  if (password.length < PASSWORD_MIN || password.length > PASSWORD_MAX) {
    return { error: 'password' };
  }
  if (input.terms !== true && input.terms !== 'on') return { error: 'terms' };

  // An external identity, when present, is the proof of the recovery address:
  // it must carry the provider's subject and the address it verified, and that
  // address is the one the account will hold.
  let identity;
  if (input.identity) {
    const provider = String(input.identity.provider || '');
    const sub = String(input.identity.sub || '');
    const identityEmail = String(input.identity.email || '').trim().toLowerCase();
    if (
      !/^[a-z0-9-]{1,32}$/.test(provider) ||
      !/^[A-Za-z0-9._~:@=+-]{1,255}$/.test(sub)
    ) {
      return { error: 'provider' };
    }
    if (input.identity.emailVerified !== true) return { error: 'provider_unverified' };
    if (identityEmail !== recovery) return { error: 'recovery' };
    identity = { provider, sub, email: recovery };
  }

  const values = { name, email, password, recovery, ...(identity ? { identity } : {}) };
  if (typeof input.termsVersion === 'string' && input.termsVersion) {
    values.termsVersion = input.termsVersion;
    values.termsAt = new Date().toISOString();
  }
  return { values };
}

// ── the volume shared with the seeder ────────────────────────────────────────
//
// `directory.json` is what the seeder last saw in the realm; `requests/` holds one
// file per sign-up, named by the address it asks for.

function directory(dir) {
  const file = path.join(dir, 'directory.json');
  try {
    const body = JSON.parse(fs.readFileSync(file, 'utf8'));
    return {
      emails: new Set(Array.isArray(body.emails) ? body.emails : []),
      orgs: new Set(Array.isArray(body.orgs) ? body.orgs : []),
    };
  } catch {
    return { emails: new Set(), orgs: new Set() };
  }
}

function requestPath(dir, email) {
  return path.join(dir, 'requests', `${email}.json`);
}

function statusOf(dir, email) {
  try {
    const body = JSON.parse(fs.readFileSync(requestPath(dir, email), 'utf8'));
    return { status: body.status === 'created' || body.status === 'failed' ? body.status : 'creating', reason: body.reason };
  } catch {
    return null;
  }
}

// What is claimed right now: the realm's own addresses, and every request still
// waiting or already made.
function held(dir) {
  const held = directory(dir);
  let names = [];
  try {
    // Dotfiles are the namespace reservations, not addresses.
    names = fs.readdirSync(path.join(dir, 'requests')).filter((name) => !name.startsWith('.'));
  } catch {
    names = [];
  }
  for (const name of names) {
    const email = name.replace(/\.json$/, '');
    const state = statusOf(dir, email);
    if (state && state.status === 'failed') continue; // the address is free again
    held.emails.add(email);
  }
  return held;
}

// The key the seeder opens the request with. Both pods carry it; the volume never
// holds a readable password.
function seal(key, plaintext) {
  const iv = crypto.randomBytes(16);
  const cipher = crypto.createCipheriv('aes-256-cbc', crypto.createHash('sha256').update(key).digest(), iv);
  const data = Buffer.concat([cipher.update(plaintext, 'utf8'), cipher.final()]);
  return { iv: iv.toString('base64'), data: data.toString('base64') };
}

/**
 * Reserves the address and records the request. The file is created with
 * `O_EXCL`, so two people racing for one address cannot both be given it: the
 * second is told it is taken, exactly as if the realm already held it.
 *
 * @param {string} dir
 * @param {string} key
 * @param {{name: string, email: string, recovery: string, password: string}} values
 */
function queueSignup(dir, key, values) {
  const requestsDir = path.join(dir, 'requests');
  fs.mkdirSync(requestsDir, { recursive: true });
  const namespace = slug(String(values.email).split('@')[0]);
  if (!namespace) return { error: 'email' };
  const token = crypto.randomBytes(8).toString('hex');
  const namespacePath = path.join(requestsDir, `.slug-${namespace}`);
  let namespaceHandle;
  try {
    namespaceHandle = fs.openSync(namespacePath, 'wx', 0o600);
  } catch (error) {
    if (error.code === 'EEXIST') return { error: 'taken' };
    console.error('[signup] could not reserve the namespace:', error.message);
    return { error: 'unavailable' };
  }
  try {
    fs.writeSync(namespaceHandle, `${values.email}\n${token}`);
  } catch (error) {
    fs.closeSync(namespaceHandle);
    try {
      fs.unlinkSync(namespacePath);
    } catch {
      // Keep the original failure.
    }
    console.error('[signup] could not write the namespace reservation:', error.message);
    return { error: 'unavailable' };
  } finally {
    try {
      fs.closeSync(namespaceHandle);
    } catch {
      // Already closed after a write failure.
    }
  }

  const releaseNamespace = () => {
    try {
      const [holder = '', heldToken = ''] = fs.readFileSync(namespacePath, 'utf8').split('\n');
      if (holder.trim() === values.email && heldToken.trim() === token) {
        fs.unlinkSync(namespacePath);
      }
    } catch {
      // Already released.
    }
  };

  const file = requestPath(dir, values.email);
  let handle;
  try {
    handle = fs.openSync(file, 'wx', 0o600);
  } catch (error) {
    if (error.code === 'EEXIST') {
      const existing = statusOf(dir, values.email);
      if (existing && existing.status === 'failed') releaseNamespace();
      return { error: 'taken' };
    }
    releaseNamespace();
    console.error('[signup] could not reserve the address:', error.message);
    return { error: 'unavailable' };
  }
  try {
    fs.writeSync(
      handle,
      JSON.stringify({
        status: 'creating',
        name: values.name,
        email: values.email,
        recovery: values.recovery,
        namespaceToken: token,
        ...(values.identity ? { identity: values.identity } : {}),
        termsVersion: values.termsVersion,
        termsAt: values.termsAt,
        secret: seal(key, values.password),
        at: new Date().toISOString(),
      }),
    );
  } catch (error) {
    console.error('[signup] could not record the request:', error.message);
    let removed = true;
    try {
      fs.unlinkSync(file);
    } catch (cleanupError) {
      if (cleanupError.code !== 'ENOENT') removed = false;
    }
    if (removed) releaseNamespace();
    return { error: 'unavailable' };
  } finally {
    fs.closeSync(handle);
  }
  return { ok: true, email: values.email };
}

module.exports = {
  isEmail,
  validateSignup,
  recoveryProblem,
  suggestEmail,
  queueSignup,
  statusOf,
  held,
  slug,
  seal,
  RESERVED_HOSTS,
  HOSTNAME_OK,
  SITE_HOST_OK,
  NAME_MAX,
  PASSWORD_MIN,
  PASSWORD_MAX,
};
