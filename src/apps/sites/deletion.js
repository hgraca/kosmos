// Records a member's request to remove their account and all its data.
//
// The portal administers nothing: it writes a request onto the volume it shares
// with the seeder, and the seeder's CronJob deletes the account 24 hours later.
// The file is the reservation: a second confirmation keeps the first schedule,
// and a tombstone from an earlier removal can be replaced by a new request.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const DELETION_PHRASE = 'delete my account';
const DELETION_DELAY_SECONDS = 24 * 60 * 60;
const MAX_SLUG = 58;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const LOGIN = /^[^\s/@]+@[^\s/@]+$/;
const SUB = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// Directories next to the site data on the shared volume; an account with
// either name would erase the control files instead of its own site.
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

function recordPath(dir, slug) {
  return path.join(dir, `${slug}.json`);
}

function readRecord(file) {
  try {
    const body = JSON.parse(fs.readFileSync(file, 'utf8'));
    return body && typeof body === 'object' ? body : null;
  } catch {
    return null;
  }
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

/**
 * Records that the account is to be removed after the grace period. An existing
 * pending request is kept, so confirming twice cannot extend the wait.
 *
 * @param {string} dir
 * @param {{login: string, slug: string}} account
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
  const file = recordPath(dir, slug);
  const nowSeconds = Math.floor(now / 1000);
  const emailHashes = [];
  for (const value of Array.isArray(account && account.emails) ? account.emails : []) {
    if (typeof value !== 'string' || !value.trim()) continue;
    const hash = crypto.createHash('sha256').update(value.trim().toLowerCase()).digest('hex');
    if (!emailHashes.includes(hash)) emailHashes.push(hash);
  }
  const record = {
    login,
    slug,
    sub: sub.toLowerCase(),
    status: 'pending',
    requestedAt: nowSeconds,
    dueAt: nowSeconds + DELETION_DELAY_SECONDS,
    emailHashes,
  };

  for (let attempt = 0; attempt < 2; attempt += 1) {
    const written = writeRecord(file, record);
    if (written.ok) return { dueAt: record.dueAt, created: true };
    if (written.error) return { error: written.error };
    const existing = readRecord(file);
    if (!existing) return { error: 'unavailable' };
    if (existing.status === 'pending' && typeof existing.dueAt === 'number') {
      if (existing.login !== login) return { error: 'conflict' };
      return { dueAt: existing.dueAt, created: false };
    }
    if (existing.status !== 'deleted' && existing.status !== 'failed') {
      return { error: 'unavailable' };
    }
    try {
      fs.unlinkSync(file);
    } catch {
      return { error: 'unavailable' };
    }
  }
  return { error: 'unavailable' };
}

function deletionStatus(dir, slug) {
  if (!validSlug(slug)) return null;
  const record = readRecord(recordPath(dir, slug));
  if (!record) return null;
  if (record.status === 'pending' && typeof record.dueAt === 'number') {
    return { status: 'pending', dueAt: record.dueAt };
  }
  if (record.status === 'failed') {
    return { status: 'failed', reason: typeof record.reason === 'string' ? record.reason : '' };
  }
  return null;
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

module.exports = {
  DELETION_PHRASE,
  DELETION_DELAY_SECONDS,
  confirmationAccepted,
  requestDeletion,
  deletionStatus,
  deletionTokenOwners,
  validSlug,
};
