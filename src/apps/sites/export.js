// The account export queue the portal writes and the seeder drains.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const TTL_MS = 24 * 60 * 60 * 1000;
const STALE_MS = 2 * 60 * 1000;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const MAX_SLUG = 58;
const LOGIN_PART = /^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$/;
const REQUEST_ID = /^[0-9a-f]{16,64}$/;

function validLogin(login) {
  const local = String(login || '').split('@')[0];
  return LOGIN_PART.test(local);
}

function validSlug(slug) {
  const value = String(slug || '');
  return value.length <= MAX_SLUG && SLUG.test(value);
}

function requestPath(dir, slug, requestId) {
  return path.join(dir, 'requests', `${slug}.${requestId}.json`);
}

function resultPath(dir, requestId) {
  return path.join(dir, 'results', `${requestId}.json`);
}

function archivePath(dir, slug, requestId) {
  return path.join(dir, 'archives', `${slug}-${requestId}.zip`);
}

function readJSON(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function writeJSON(file, body) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const temp = `${file}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`;
  fs.writeFileSync(temp, JSON.stringify(body));
  fs.renameSync(temp, file);
}

function remove(...files) {
  for (const file of files) fs.rmSync(file, { force: true });
}

function requestFiles(dir, slug) {
  let names;
  try {
    names = fs.readdirSync(path.join(dir, 'requests'));
  } catch {
    return [];
  }
  const requests = [];
  for (const name of names) {
    if (!name.startsWith(`${slug}.`) || !name.endsWith('.json')) continue;
    const body = readJSON(path.join(dir, 'requests', name));
    if (!body || body.slug !== slug || typeof body.requestId !== 'string') continue;
    if (!REQUEST_ID.test(body.requestId)) continue;
    if (name !== `${slug}.${body.requestId}.json`) continue;
    requests.push(body);
  }
  return requests.sort(
    (a, b) => Number(b.requestedAt) - Number(a.requestedAt) || b.requestId.localeCompare(a.requestId),
  );
}

function readRequest(dir, slug) {
  return requestFiles(dir, slug)[0] || null;
}

function readResult(dir, requestId) {
  if (!REQUEST_ID.test(requestId)) return null;
  const body = readJSON(resultPath(dir, requestId));
  if (!body || body.requestId !== requestId || typeof body.status !== 'string') return null;
  return body;
}

function ownerMatches(request, subject) {
  return subject === undefined || request.subject === subject;
}

function stale(request, now) {
  const started = Number(request.requestedAt);
  return Number.isFinite(started) && started > 0 && now - started >= STALE_MS;
}

// A request another subject still owns is not this caller's to replace.
function active(request, result, dir, slug, now) {
  if (now - Number(request.requestedAt) >= TTL_MS) return false;
  if (!result) return !stale(request, now);
  if (result.status === 'preparing' || result.status === 'queued') {
    return !stale(request, now);
  }
  if (result.status === 'ready') {
    const archive = archivePath(dir, slug, request.requestId);
    return fs.existsSync(archive) && readyAtOf(result, archive, now) !== null;
  }
  return false;
}

function readyAtOf(result, archive, now) {
  let readyAt = Number(result.readyAt);
  if (!Number.isFinite(readyAt) || readyAt <= 0) {
    try {
      readyAt = fs.statSync(archive).mtimeMs;
    } catch {
      return null;
    }
  }
  return now - readyAt < TTL_MS ? readyAt : null;
}

function status(dir, slug, now = Date.now(), subject) {
  if (!validSlug(slug)) return { status: 'none' };
  const request = readRequest(dir, slug);
  if (!request || !ownerMatches(request, subject)) return { status: 'none' };
  const result = readResult(dir, request.requestId);
  if (!result) {
    if (now - Number(request.requestedAt) >= TTL_MS) return { status: 'none' };
    if (stale(request, now)) return { status: 'failed', error: 'the export stalled. Try again.' };
    return { status: 'preparing' };
  }
  if (result.status === 'preparing' || result.status === 'queued') {
    if (stale(request, now)) return { status: 'failed', error: 'the export stalled. Try again.' };
    return { status: 'preparing' };
  }
  if (result.status === 'failed') {
    return {
      status: 'failed',
      error: typeof result.error === 'string' && result.error ? result.error : 'the export failed',
    };
  }
  if (result.status === 'ready') {
    const archive = archivePath(dir, slug, request.requestId);
    if (!fs.existsSync(archive)) return { status: 'preparing' };
    const readyAt = readyAtOf(result, archive, now);
    if (readyAt === null) {
      remove(archive, resultPath(dir, request.requestId));
      return { status: 'none' };
    }
    return { status: 'ready', filename: `${slug}.zip`, readyAt, requestId: request.requestId };
  }
  if (result.status === 'claimed') return { status: 'none' };
  return { status: 'preparing' };
}

function queue(dir, slug, login, subject) {
  if (!validSlug(slug)) return { error: 'slug' };
  const now = Date.now();
  const current = readRequest(dir, slug);
  const result = current ? readResult(dir, current.requestId) : null;
  if (current && ownerMatches(current, subject)) {
    if (
      (!result || result.status === 'preparing' || result.status === 'queued') &&
      !stale(current, now)
    ) {
      return { status: 'preparing' };
    }
    if (result && result.status === 'ready') {
      const archive = archivePath(dir, slug, current.requestId);
      if (fs.existsSync(archive)) {
        const readyAt = readyAtOf(result, archive, now);
        if (readyAt !== null) {
          return {
            status: 'ready',
            filename: `${slug}.zip`,
            readyAt,
            requestId: current.requestId,
          };
        }
      }
    }
  } else if (current && active(current, result, dir, slug, now)) {
    return { status: 'none' };
  }
  if (current) {
    remove(
      archivePath(dir, slug, current.requestId),
      resultPath(dir, current.requestId),
      requestPath(dir, slug, current.requestId),
    );
  }
  const requestId = crypto.randomBytes(12).toString('hex');
  const requestedAt = Date.now();
  writeJSON(requestPath(dir, slug, requestId), {
    slug,
    login: String(login || ''),
    subject: typeof subject === 'string' ? subject : '',
    requestId,
    status: 'queued',
    requestedAt,
  });
  return { status: 'preparing' };
}

function archiveFor(dir, slug, now = Date.now(), subject) {
  if (!validSlug(slug)) return null;
  const request = readRequest(dir, slug);
  if (!request || !ownerMatches(request, subject)) return null;
  const result = readResult(dir, request.requestId);
  if (!result || result.status !== 'ready') return null;
  const archive = archivePath(dir, slug, request.requestId);
  if (!fs.existsSync(archive) || readyAtOf(result, archive, now) === null) return null;
  return archive;
}

function claimArchive(dir, slug, subject) {
  if (!validSlug(slug)) return null;
  const request = readRequest(dir, slug);
  if (!request || !ownerMatches(request, subject)) return null;
  const result = readResult(dir, request.requestId);
  if (!result || result.status !== 'ready') return null;
  const archive = archivePath(dir, slug, request.requestId);
  if (!fs.existsSync(archive) || readyAtOf(result, archive, Date.now()) === null) return null;
  const claimed = path.join(
    dir,
    'archives',
    `${slug}.zip.${crypto.randomBytes(6).toString('hex')}.downloading`,
  );
  try {
    fs.renameSync(archive, claimed);
    const now = new Date();
    fs.utimesSync(claimed, now, now);
  } catch {
    fs.rmSync(claimed, { force: true });
    return null;
  }
  try {
    writeJSON(resultPath(dir, request.requestId), { ...result, status: 'claimed' });
  } catch {
    try {
      fs.renameSync(claimed, archive);
    } catch {
      // the claimed file is cleaned up by the stale sweep
    }
    return null;
  }
  return claimed;
}

module.exports = {
  TTL_MS,
  validLogin,
  validSlug,
  validRequestId: (value) => REQUEST_ID.test(String(value || '')),
  queue,
  status,
  archiveFor,
  claimArchive,
};
