// Records a member's request to remove their account and all its data.
//
// The portal administers nothing: it writes a request onto the volume it shares
// with the seeder, and the seeder's CronJob deletes the account 24 hours later.
// Pending requests use one hashed slot per slug; tombstones are immutable.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const DELETION_PHRASE = 'delete my account';
const DELETION_DELAY_SECONDS = 24 * 60 * 60;
const MAX_SLUG = 58;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const LOGIN = /^[^\s/@]+@[^\s/@]+$/;
const SUB = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CONTROL_DIRS = new Set(['deletions', 'signup']);

function validSlug(slug) {
  return (
    typeof slug === 'string' &&
    slug.length <= MAX_SLUG &&
    SLUG.test(slug) &&
    !CONTROL_DIRS.has(slug)
  );
}

function validLogin(login) {
  return typeof login === 'string' && login.length <= 254 && LOGIN.test(login);
}

function confirmationAccepted(value) {
  return String(value ?? '').trim() === DELETION_PHRASE;
}

function sha256(value) {
  return crypto.createHash('sha256').update(value).digest('hex');
}

function deletionKey(slug) {
  return sha256(String(slug));
}

function loginKey(login) {
  return sha256(String(login));
}

function pendingPath(dir, slugHash) {
  return path.join(dir, `${slugHash}.pending.json`);
}

function addressHashes(login, emails) {
  const hashes = [];
  const values = [login, ...(Array.isArray(emails) ? emails : [])];
  for (const value of values) {
    if (typeof value !== 'string' || !value.trim()) continue;
    const hash = sha256(value.trim().toLowerCase());
    if (!hashes.includes(hash)) hashes.push(hash);
  }
  return hashes;
}

function readRecord(file) {
  try {
    const body = JSON.parse(fs.readFileSync(file, 'utf8'));
    return body && typeof body === 'object' ? body : null;
  } catch {
    return null;
  }
}

function listRecords(dir) {
  let names;
  try {
    names = fs.readdirSync(dir).filter((name) => name.endsWith('.json'));
  } catch (error) {
    if (error.code === 'ENOENT') return [];
    throw error;
  }
  const records = [];
  for (const name of names) {
    const file = path.join(dir, name);
    const record = readRecord(file);
    if (!record) continue;
    let slugHash = typeof record.slugHash === 'string' ? record.slugHash : '';
    if (!/^[0-9a-f]{64}$/.test(slugHash) && validSlug(record.slug)) {
      slugHash = deletionKey(record.slug);
    }
    if (!slugHash) continue;
    records.push({ file, record: { ...record, slugHash } });
  }
  return records;
}

// Write the complete request to a sibling, then publish it with a hard link:
// link(2) is atomic and fails with EEXIST when the destination already has a
// writer, so the seeder never sees a half-written file at the final name.
function writeRecord(file, record) {
  const temp = `${file}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`;
  let handle;
  try {
    handle = fs.openSync(temp, 'wx', 0o600);
    fs.writeSync(handle, JSON.stringify(record));
    fs.closeSync(handle);
    handle = undefined;
    try {
      fs.linkSync(temp, file);
      return { ok: true };
    } catch (error) {
      if (error.code === 'EEXIST') return { exists: true };
      console.error('[deletion] could not publish the request:', error.message);
      return { error: 'unavailable' };
    }
  } catch (error) {
    console.error('[deletion] could not write the request:', error.message);
    return { error: 'unavailable' };
  } finally {
    if (handle !== undefined) {
      try {
        fs.closeSync(handle);
      } catch {
        // Keep the original failure.
      }
    }
    try {
      fs.unlinkSync(temp);
    } catch {
      // The temp file was already removed or never created.
    }
  }
}

function pendingResult(dir, slugHash, login) {
  for (const { record } of listRecords(dir)) {
    if (record.slugHash !== slugHash) continue;
    if (record.status !== 'pending' || typeof record.dueAt !== 'number') continue;
    if (record.login !== login) return { error: 'conflict' };
    return { dueAt: record.dueAt, created: false };
  }
  return null;
}

/**
 * Records that the account is to be removed after the grace period. An existing
 * pending request is kept, so confirming twice cannot extend the wait.
 *
 * @param {string} dir
 * @param {{login: string, slug: string, sub: string, emails?: string[]}} account
 * @param {number} [now] milliseconds
 */
function requestDeletion(dir, account, now = Date.now()) {
  const login = account && account.login;
  const slug = account && account.slug;
  // The Keycloak subject outlives the login, so removal erases the member's
  // rows by this id instead of an address another account may later hold.
  const sub = account && account.sub;
  if (!validLogin(login) || !validSlug(slug) || typeof sub !== 'string' || !SUB.test(sub)) {
    return { error: 'invalid' };
  }
  try {
    fs.mkdirSync(dir, { recursive: true });
  } catch (error) {
    console.error('[deletion] could not create the request directory:', error.message);
    return { error: 'unavailable' };
  }
  const slugHash = deletionKey(slug);
  const loginHash = loginKey(login);
  const emailHashes = addressHashes(login, account && account.emails);
  try {
    const existing = pendingResult(dir, slugHash, login);
    if (existing) return existing;
  } catch (error) {
    console.error('[deletion] could not inspect existing requests:', error.message);
    return { error: 'unavailable' };
  }
  const nowSeconds = Math.floor(now / 1000);
  const record = {
    slugHash,
    loginHash,
    login,
    slug,
    sub: sub.toLowerCase(),
    status: 'pending',
    requestedAt: nowSeconds,
    dueAt: nowSeconds + DELETION_DELAY_SECONDS,
    emailHashes,
  };
  const file = pendingPath(dir, slugHash);
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const written = writeRecord(file, record);
    if (written.ok) return { dueAt: record.dueAt, created: true };
    if (written.error) return { error: written.error };
    try {
      const raced = pendingResult(dir, slugHash, login);
      if (raced) return raced;
    } catch (error) {
      console.error('[deletion] could not inspect the raced request:', error.message);
      return { error: 'unavailable' };
    }
    const leftover = readRecord(file);
    if (leftover && (leftover.status === 'failed' || leftover.status === 'deleted')) {
      try {
        fs.unlinkSync(file);
      } catch (error) {
        if (error.code !== 'ENOENT') return { error: 'unavailable' };
      }
      continue;
    }
    return { error: 'conflict' };
  }
  return { error: 'unavailable' };
}

const DELETION_STATUSES = new Set(['pending', 'deleted', 'failed', 'protected']);

function matchesSlugFile(name, slugHash) {
  if (!name.endsWith('.json')) return false;
  if (name.startsWith(`${slugHash}.`)) return true;
  const stem = name.slice(0, -5);
  return validSlug(stem) && deletionKey(stem) === slugHash;
}

function scanRecordsFor(dir, slugHash) {
  let names;
  try {
    names = fs.readdirSync(dir).filter((name) => name.endsWith('.json'));
  } catch (error) {
    return { error: error.code === 'ENOENT' ? null : 'unreadable', records: [] };
  }
  const records = [];
  for (const name of names) {
    if (!matchesSlugFile(name, slugHash)) continue;
    const record = readRecord(path.join(dir, name));
    if (!record || typeof record !== 'object' || Array.isArray(record)) {
      return { error: 'unreadable', records: [] };
    }
    let recordHash = typeof record.slugHash === 'string' ? record.slugHash : '';
    if (!/^[0-9a-f]{64}$/.test(recordHash) && validSlug(record.slug)) {
      recordHash = deletionKey(record.slug);
    }
    if (recordHash !== slugHash || !DELETION_STATUSES.has(record.status)) {
      return { error: 'unreadable', records: [] };
    }
    if (record.status === 'pending' && typeof record.dueAt !== 'number') {
      return { error: 'unreadable', records: [] };
    }
    records.push(record);
  }
  return { error: null, records };
}

// True when the seeder has already erased this account: a still-valid portal
// session must not start new work for a deleted tombstone.
function deletionTombstoned(dir, slug) {
  if (!validSlug(slug)) return false;
  const { error, records } = scanRecordsFor(dir, deletionKey(slug));
  if (error) return false;
  return records.some((record) => record.status === 'deleted');
}

function deletionStatus(dir, slug) {
  if (!validSlug(slug)) return null;
  const { error, records } = scanRecordsFor(dir, deletionKey(slug));
  if (error) return { status: 'unreadable' };
  let failed = null;
  for (const record of records) {
    if (record.status === 'pending') return { status: 'pending', dueAt: record.dueAt };
    if (record.status === 'failed') {
      failed = { status: 'failed', reason: typeof record.reason === 'string' ? record.reason : '' };
    }
  }
  return failed;
}

function deletionProtected(dir, slug) {
  if (!validSlug(slug)) return false;
  const { error, records } = scanRecordsFor(dir, deletionKey(slug));
  if (error) return true;
  return records.some((record) => record.status === 'protected');
}

// The Forgejo usernames whose cached tokens the seeder reuses; the seeder
// publishes them next to the requests so the portal can refuse those accounts.
function deletionTokenOwners(dir) {
  if (!dir) return [];
  try {
    return fs
      .readFileSync(path.join(dir, '.token-owner'), 'utf8')
      .split('\n')
      .map((line) => line.trim())
      .filter((line) => /^[A-Za-z0-9._-]{1,64}$/.test(line));
  } catch {
    return [];
  }
}

// The realm-declared logins the seeder publishes; the portal refuses their
// self-service removal and points at the operator procedure.
function deletionDeclaredAccounts(dir) {
  if (!dir) throw new Error('the deletion directory is not configured');
  return fs
    .readFileSync(path.join(dir, '.declared'), 'utf8')
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.length <= 254 && /^[^\s]+$/.test(line));
}

module.exports = {
  DELETION_PHRASE,
  DELETION_DELAY_SECONDS,
  confirmationAccepted,
  deletionKey,
  requestDeletion,
  deletionStatus,
  deletionTombstoned,
  deletionProtected,
  deletionTokenOwners,
  deletionDeclaredAccounts,
  validSlug,
};
