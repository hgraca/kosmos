// Landing calendar events and contacts in Nextcloud for a member whose account
// has no password: the importer mints a short-lived app password through the
// Nextcloud pod, writes through CalDAV/CardDAV into the default collections,
// and revokes the app password when the job ends.
const crypto = require('node:crypto');
const { execFile } = require('node:child_process');

// Asynchronous and bounded: a kubectl exec blocks only the promise, not the
// worker's event loop, so the heartbeat and cancellation checks keep running.
function defaultRun(command, args, { timeoutMs = 30000 } = {}) {
  return new Promise((resolve) => {
    execFile(
      command,
      args,
      { encoding: 'utf8', timeout: timeoutMs, maxBuffer: 4 * 1024 * 1024 },
      (error, stdout, stderr) => {
        const code = error && typeof error.code === 'number' ? error.code : error ? -1 : 0;
        resolve({ status: code, stdout: stdout || '', stderr: stderr || '' });
      },
    );
  });
}

function occArgs(namespace, uid, command) {
  return [
    '-n',
    namespace,
    'exec',
    '-c',
    'nextcloud',
    'deployment/nextcloud',
    '--',
    'runuser',
    '-u',
    'www-data',
    '--',
    'php',
    '/var/www/html/occ',
    command,
    uid,
  ];
}

async function mintAppPassword({ run = defaultRun, namespace = 'talos-cloud', uid, name = 'talos-import' } = {}) {
  if (!/^[^\s]+@[^\s]+$|^[^\s/]+$/.test(String(uid || ''))) {
    return { error: 'uid' };
  }
  const result = await run('kubectl', [
    '-n',
    namespace,
    'exec',
    '-c',
    'nextcloud',
    'deployment/nextcloud',
    '--',
    'runuser',
    '-u',
    'www-data',
    '--',
    'php',
    '/var/www/html/occ',
    'user:auth-tokens:add',
    `--name=${name}`,
    uid,
  ]);
  if (result.status !== 0) return { error: (result.stderr || result.stdout || 'occ failed').trim().slice(0, 200) };
  const match = /app password:\s*(\S+)/i.exec(result.stdout);
  if (!match) return { error: 'no app password was returned' };
  return { token: match[1], name };
}

// Best effort: a failed revoke leaves a named token the member can see and
// remove; the import result never hinges on it.
async function revokeAppPassword({ run = defaultRun, namespace = 'talos-cloud', uid, name = 'talos-import' } = {}) {
  const listed = await run('kubectl', [...occArgs(namespace, uid, 'user:auth-tokens:list'), '--output=json']);
  if (listed.status !== 0) return { revoked: false };
  let tokens;
  try {
    tokens = JSON.parse(listed.stdout);
  } catch {
    return { revoked: false };
  }
  const rows = Array.isArray(tokens) ? tokens : Array.isArray(tokens.tokens) ? tokens.tokens : [];
  const ours = rows.filter((row) => row && row.name === name && row.id !== undefined);
  let revoked = false;
  for (const row of ours) {
    const removed = await run('kubectl', [...occArgs(namespace, uid, 'user:auth-tokens:delete'), String(row.id)]);
    if (removed.status === 0) revoked = true;
  }
  return { revoked, found: ours.length };
}

// A crashed job can leave its job-named app password behind: the next job for
// the same member (one import per member at a time) removes leftovers before
// minting its own. Only token names shaped like an importer attempt
// (`talos-import-<24 hex request id>-<8 hex attempt>`) are swept, never a
// member's own token that merely shares the prefix; and each attempt carries
// its own name, so a stale worker's revoke can never hit a replacement's.
const JOB_TOKEN_NAME = /^talos-import-[0-9a-f]{24}-[0-9a-f]{8}$/;

async function revokeJobTokens({ run = defaultRun, namespace = 'talos-cloud', uid, shouldContinue } = {}) {
  const listed = await run('kubectl', [...occArgs(namespace, uid, 'user:auth-tokens:list'), '--output=json']);
  if (listed.status !== 0) return { revoked: 0 };
  let tokens;
  try {
    tokens = JSON.parse(listed.stdout);
  } catch {
    return { revoked: 0 };
  }
  const rows = Array.isArray(tokens) ? tokens : Array.isArray(tokens.tokens) ? tokens.tokens : [];
  let revoked = 0;
  for (const row of rows) {
    if (!row || row.id === undefined || !JOB_TOKEN_NAME.test(String(row.name || ''))) continue;
    // Stop the sweep the moment the lease is lost, so a stale attempt never
    // revokes a replacement worker's token.
    if (typeof shouldContinue === 'function' && !shouldContinue()) break;
    const removed = await run('kubectl', [...occArgs(namespace, uid, 'user:auth-tokens:delete'), String(row.id)]);
    if (removed.status === 0) revoked += 1;
  }
  return { revoked };
}

function authHeader(uid, token) {
  return `Basic ${Buffer.from(`${uid}:${token}`, 'utf8').toString('base64')}`;
}

function collectionResponses(xml) {
  const out = [];
  const response = /<(?:[a-z]+:)?response\b[^>]*>([\s\S]*?)<\/(?:[a-z]+:)?response>/gi;
  let match;
  while ((match = response.exec(String(xml || ''))) !== null) {
    const body = match[1];
    const href = /<(?:[a-z]+:)?href\b[^>]*>([^<]+)<\/(?:[a-z]+:)?href>/i.exec(body);
    const display = /<(?:[a-z]+:)?displayname\b[^>]*>([^<]*)<\/(?:[a-z]+:)?displayname>/i.exec(body);
    out.push({
      href: href ? href[1].trim() : '',
      name: display ? display[1].trim() : '',
      calendar: /calendar\s*\/>/i.test(body),
      addressBook: /addressbook\s*\/>/i.test(body),
    });
  }
  return out;
}

async function propfind(fetchImpl, url, auth, depth = '1') {
  const answer = await fetchImpl(url, {
    method: 'PROPFIND',
    headers: {
      authorization: auth,
      depth,
      'content-type': 'application/xml; charset=utf-8',
    },
    body: '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cr="urn:ietf:params:xml:ns:carddav"><d:prop><d:resourcetype/><d:displayname/></d:prop></d:propfind>',
  });
  if (!answer.ok && answer.status !== 207) throw new Error(`dav ${answer.status}`);
  return collectionResponses(await answer.text());
}

function pickCollection(entries, kind, preferred) {
  const wanted = entries.filter((entry) => entry.href && entry[kind]);
  if (!wanted.length) return null;
  const preferredMatch = wanted.find((entry) => new RegExp(`/${preferred}/?$`).test(entry.href));
  return preferredMatch || wanted[0];
}

let counter = 0;
// A sanitized source UID can collide (`a/b c` and `a_b_c`), so a digest of the
// original id suffixes every resource name: distinct records never share a URL.
function objectName(prefix, id) {
  const raw = String(id || '');
  const safe = raw.replace(/[^a-zA-Z0-9._-]+/g, '_').slice(0, 80) || `${Date.now()}-${++counter}`;
  const digest = crypto.createHash('sha256').update(raw).digest('hex').slice(0, 12);
  return `${prefix}${safe}-${digest}`;
}

function createNextcloud({ base, uid, token, fetchImpl = fetch } = {}) {
  const root = String(base || '').replace(/\/+$/, '');
  const auth = authHeader(uid, token);
  return {
    async defaultCalendar() {
      const entries = await propfind(
        fetchImpl,
        `${root}/remote.php/dav/calendars/${encodeURIComponent(uid)}/`,
        auth,
      );
      return pickCollection(entries, 'calendar', 'personal');
    },
    async defaultAddressBook() {
      const entries = await propfind(
        fetchImpl,
        `${root}/remote.php/dav/addressbooks/users/${encodeURIComponent(uid)}/`,
        auth,
      );
      return pickCollection(entries, 'addressBook', 'contacts');
    },
    async putEvent(calendarHref, eventId, ics) {
      const url = `${root}${calendarHref}${encodeURIComponent(objectName('import-', eventId))}.ics`;
      const answer = await fetchImpl(url, {
        method: 'PUT',
        headers: { authorization: auth, 'content-type': 'text/calendar; charset=utf-8' },
        body: ics,
      });
      if (!answer.ok && answer.status !== 201 && answer.status !== 204) {
        throw new Error(`caldav ${answer.status}`);
      }
      return url;
    },
    async putContact(addressBookHref, contactId, vcard) {
      const url = `${root}${addressBookHref}${encodeURIComponent(objectName('import-', contactId))}.vcf`;
      const answer = await fetchImpl(url, {
        method: 'PUT',
        headers: { authorization: auth, 'content-type': 'text/vcard; charset=utf-8' },
        body: vcard,
      });
      if (!answer.ok && answer.status !== 201 && answer.status !== 204) {
        throw new Error(`carddav ${answer.status}`);
      }
      return url;
    },
  };
}

module.exports = {
  defaultRun,
  mintAppPassword,
  revokeAppPassword,
  revokeJobTokens,
  authHeader,
  collectionResponses,
  pickCollection,
  createNextcloud,
  objectName,
};
