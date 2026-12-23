// Page-view usage: raw views of the sites server, the daily rollups the
// backoffice reads, and the daily-rotated visitor hash — no IP is stored.
const crypto = require('node:crypto');

const SOURCE_SITES = 'sites';
const SOURCE_EDGE = 'edge';
const RETENTION_DAYS = 30;
const DEFAULT_RANGE_DAYS = 30;
const MAX_RANGE_DAYS = 365;
const MAX_LIST = 20;
const MAX_PATH_LENGTH = 512;
const MAX_HOST_LENGTH = 255;
const OPERATOR_PREFIXES = ['/admin', '/backoffice'];
const VIEW_STATUSES = new Set([200, 304]);

const SCHEMA = `CREATE TABLE IF NOT EXISTS page_views (
  id bigserial PRIMARY KEY,
  day date NOT NULL,
  viewed_at timestamptz NOT NULL DEFAULT now(),
  host text NOT NULL,
  path text NOT NULL,
  status smallint NOT NULL,
  member_login text,
  visitor_hash text
);
CREATE INDEX IF NOT EXISTS page_views_day_idx ON page_views (day);
CREATE TABLE IF NOT EXISTS usage_daily (
  day date NOT NULL,
  source text NOT NULL,
  host text NOT NULL,
  path text NOT NULL,
  member_login text NOT NULL DEFAULT '',
  views bigint NOT NULL DEFAULT 0,
  PRIMARY KEY (day, source, host, path, member_login)
);
CREATE TABLE IF NOT EXISTS usage_visitors (
  day date NOT NULL,
  source text NOT NULL,
  host text NOT NULL,
  visitor_hash text NOT NULL,
  PRIMARY KEY (day, source, host, visitor_hash)
);
CREATE TABLE IF NOT EXISTS usage_visitor_days (
  day date NOT NULL,
  source text NOT NULL,
  host text NOT NULL,
  visitors bigint NOT NULL DEFAULT 0,
  PRIMARY KEY (day, source, host)
)`;

async function ensureSchema(pool) {
  await pool.query(SCHEMA);
}

function dayOf(date = new Date()) {
  return date.toISOString().slice(0, 10);
}

function addDays(day, offset) {
  const [year, month, date] = day.split('-').map(Number);
  return new Date(Date.UTC(year, month - 1, date + offset)).toISOString().slice(0, 10);
}

function normaliseHost(value) {
  const host = String(value || '').split(':')[0].trim().toLowerCase();
  if (!host || host.length > MAX_HOST_LENGTH || !/^[a-z0-9.-]+$/.test(host)) return '';
  return host;
}

function normalisePath(value) {
  const raw = String(value || '').split('?')[0].split('#')[0];
  let decoded;
  try {
    decoded = decodeURIComponent(raw);
  } catch {
    return '';
  }
  let path = decoded.startsWith('/') ? decoded : `/${decoded}`;
  path = path.replace(/\/{2,}/g, '/');
  if (path.length > 1 && path.endsWith('/')) path = path.slice(0, -1);
  return path.length > MAX_PATH_LENGTH ? '' : path;
}

function isOperatorPath(path) {
  return OPERATOR_PREFIXES.some((prefix) => path === prefix || path.startsWith(`${prefix}/`));
}

function isRecordablePath(path) {
  return Boolean(path) && !isOperatorPath(path);
}

function isPlatformHost(host, domain = require('./hosts').DEFAULT_DOMAIN) {
  return host === domain || host.endsWith(`.${domain}`);
}

// The key rotates by UTC day, so a hash only tells visitors apart within a day.
function dailyKey(secret, day) {
  return crypto.createHmac('sha256', String(secret || '')).update(`usage-day:${day}`).digest();
}

function visitorHash(secret, day, identity) {
  if (!secret || !identity) return '';
  return crypto.createHmac('sha256', dailyKey(secret, day)).update(String(identity)).digest('hex').slice(0, 32);
}

function memberIdentity(login) {
  return `member:${String(login || '').trim().toLowerCase()}`;
}

function ipIdentity(ip) {
  const value = String(ip || '').trim();
  return value && value !== 'unknown' ? `ip:${value}` : '';
}

// The view the sites server records: GET responses for an HTML page that was
// actually served. Operator surfaces stay out of the report.
function siteView(input = {}) {
  const method = String(input.method || 'GET').toUpperCase();
  if (method !== 'GET') return null;
  if (Number(input.status) !== 200) return null;
  const host = normaliseHost(input.host);
  const path = normalisePath(input.path);
  if (!host || !isRecordablePath(path)) return null;
  return {
    day: input.day || dayOf(input.now || new Date()),
    host,
    path,
    status: 200,
    memberLogin: String(input.login || '').trim(),
    clientIp: String(input.ip || '').trim(),
  };
}

function validateRange(value) {
  if (value === undefined || value === null || value === '') return { days: DEFAULT_RANGE_DAYS };
  const text = String(value);
  if (!/^[0-9]{1,3}$/.test(text)) return { error: 'days' };
  const days = Number(text);
  if (days < 1 || days > MAX_RANGE_DAYS) return { error: 'days' };
  return { days };
}

function validateHost(value) {
  if (value === undefined || value === null || value === '') return { host: '' };
  const host = normaliseHost(value);
  if (!host) return { error: 'host' };
  return { host };
}

async function recordUsage(pool, batch = {}) {
  const daily = Array.isArray(batch.daily) ? batch.daily : [];
  const visitors = Array.isArray(batch.visitors) ? batch.visitors : [];
  if (!daily.length && !visitors.length) return { daily: 0, visitors: 0 };
  // One transaction: a retry after a partial failure must not add views twice.
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    if (daily.length) {
      await client.query(
        `INSERT INTO usage_daily (day, source, host, path, member_login, views)
         SELECT * FROM unnest($1::date[], $2::text[], $3::text[], $4::text[], $5::text[], $6::bigint[])
         ON CONFLICT (day, source, host, path, member_login)
         DO UPDATE SET views = usage_daily.views + EXCLUDED.views`,
        [
          daily.map((row) => row.day),
          daily.map((row) => row.source),
          daily.map((row) => row.host),
          daily.map((row) => row.path),
          daily.map((row) => row.memberLogin || ''),
          daily.map((row) => Number(row.views) || 0),
        ],
      );
    }
    if (visitors.length) {
      await client.query(
        `INSERT INTO usage_visitors (day, source, host, visitor_hash)
         SELECT * FROM unnest($1::date[], $2::text[], $3::text[], $4::text[])
         ON CONFLICT (day, source, host, visitor_hash) DO NOTHING`,
        [
          visitors.map((row) => row.day),
          visitors.map((row) => row.source),
          visitors.map((row) => row.host),
          visitors.map((row) => row.visitorHash),
        ],
      );
    }
    await client.query('COMMIT');
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
  return { daily: daily.length, visitors: visitors.length };
}

function viewRow(view, secret) {
  const memberLogin = String(view.memberLogin || '').trim();
  const identity = memberLogin ? memberIdentity(memberLogin) : ipIdentity(view.clientIp);
  const hash = visitorHash(secret, view.day, identity) || null;
  return { day: view.day, host: view.host, path: view.path, status: view.status, login: memberLogin, hash };
}

// Writes a batch of site views in one transaction: raw rows, daily rollups and
// the host and day-level visitor hashes.
async function recordViews(pool, views, secret) {
  const list = Array.isArray(views) ? views.filter(Boolean) : [];
  if (!list.length) return { recorded: 0 };
  const rows = list.map((view) => viewRow(view, secret));
  const days = rows.map((row) => row.day);
  const hosts = rows.map((row) => row.host);
  const paths = rows.map((row) => row.path);
  const statuses = rows.map((row) => row.status);
  const logins = rows.map((row) => row.login || null);
  const hashes = rows.map((row) => row.hash);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(
      `INSERT INTO page_views (day, host, path, status, member_login, visitor_hash)
       SELECT * FROM unnest($1::date[], $2::text[], $3::text[], $4::smallint[], $5::text[], $6::text[])`,
      [days, hosts, paths, statuses, logins, hashes],
    );
    await client.query(
      `INSERT INTO usage_daily (day, source, host, path, member_login, views)
       SELECT day, $5, host, path, COALESCE(member_login, ''), COUNT(*)::bigint
       FROM unnest($1::date[], $2::text[], $3::text[], $4::text[]) AS v(day, host, path, member_login)
       GROUP BY day, host, path, member_login
       ON CONFLICT (day, source, host, path, member_login)
       DO UPDATE SET views = usage_daily.views + EXCLUDED.views`,
      [days, hosts, paths, logins, SOURCE_SITES],
    );
    await client.query(
      `INSERT INTO usage_visitors (day, source, host, visitor_hash)
       SELECT DISTINCT day, $4, host, hash
       FROM unnest($1::date[], $2::text[], $3::text[]) AS v(day, host, hash)
       WHERE hash IS NOT NULL
       UNION ALL
       SELECT DISTINCT day, $4, '*', hash
       FROM unnest($1::date[], $3::text[]) AS v(day, hash)
       WHERE hash IS NOT NULL
       ON CONFLICT (day, source, host, visitor_hash) DO NOTHING`,
      [days, hosts, hashes, SOURCE_SITES],
    );
    await client.query('COMMIT');
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
  return { recorded: list.length };
}

async function recordPageView(pool, view, secret) {
  await recordViews(pool, [view], secret);
  return { recorded: true };
}

// Buffers site views and writes them in bounded batches, so a traffic burst
// cannot pile unbounded writes onto the small database pool.
function createViewBuffer(options = {}) {
  const pool = options.pool;
  const ensure = options.ensureSchema || (() => Promise.resolve());
  const secret = options.secret || '';
  const maxPending = Number(options.maxPending) > 0 ? Number(options.maxPending) : 1000;
  const onError = options.onError || (() => {});
  const pending = [];
  let dropped = 0;
  let flushing = false;
  let inFlight = Promise.resolve();

  function add(view) {
    if (!view) return false;
    if (pending.length >= maxPending) {
      dropped += 1;
      return false;
    }
    pending.push(view);
    return true;
  }

  function flush() {
    if (flushing) return inFlight;
    if (!pending.length) return Promise.resolve();
    flushing = true;
    const batch = pending.splice(0, pending.length);
    inFlight = (async () => {
      try {
        await ensure();
        await recordViews(pool, batch, secret);
      } catch (error) {
        dropped += batch.length;
        onError(error);
      } finally {
        flushing = false;
      }
    })();
    return inFlight;
  }

  // Waits for any write in flight and flushes everything buffered meanwhile.
  async function drain() {
    while (flushing || pending.length) {
      await (flushing ? inFlight : flush());
      if (!flushing && !pending.length) return;
    }
  }

  return {
    add,
    flush,
    drain,
    get pending() {
      return pending.length;
    },
    get dropped() {
      return dropped;
    },
  };
}

// Erasure of a member's usage history: raw views, per-member rollup rows and the
// member's daily visitor hashes (host and day-level), in one transaction.
async function forgetMember(pool, login, secret) {
  const memberLogin = String(login || '').trim();
  if (!memberLogin) return { removed: false };
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const days = await client.query(
      'SELECT DISTINCT day::text AS day FROM page_views WHERE member_login = $1',
      [memberLogin],
    );
    const hashes = ((days && days.rows) || [])
      .map((row) => visitorHash(secret, String(row.day), memberIdentity(memberLogin)))
      .filter(Boolean);
    const raw = await client.query('DELETE FROM page_views WHERE member_login = $1', [memberLogin]);
    const daily = await client.query('DELETE FROM usage_daily WHERE member_login = $1', [memberLogin]);
    let visitors = { rowCount: 0 };
    if (hashes.length) {
      visitors = await client.query(
        'DELETE FROM usage_visitors WHERE visitor_hash = ANY($1::text[])',
        [hashes],
      );
    }
    await client.query('COMMIT');
    return {
      removed: true,
      raw: (raw && raw.rowCount) || 0,
      daily: (daily && daily.rowCount) || 0,
      visitors: (visitors && visitors.rowCount) || 0,
    };
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function finaliseUsage(pool, today = dayOf(), retentionDays = RETENTION_DAYS) {
  const finalised = await pool.query(
    `INSERT INTO usage_visitor_days (day, source, host, visitors)
     SELECT day, source, host, COUNT(*)::bigint
     FROM usage_visitors
     WHERE day < $1::date
     GROUP BY day, source, host
     ON CONFLICT (day, source, host) DO UPDATE SET visitors = EXCLUDED.visitors`,
    [today],
  );
  const visitors = await pool.query(
    'DELETE FROM usage_visitors WHERE day < $1::date - $2::int',
    [today, retentionDays],
  );
  const views = await pool.query(
    'DELETE FROM page_views WHERE day < $1::date - $2::int',
    [today, retentionDays],
  );
  return {
    finalised: (finalised && finalised.rowCount) || 0,
    prunedVisitors: (visitors && visitors.rowCount) || 0,
    prunedViews: (views && views.rowCount) || 0,
  };
}

function numberOrZero(value) {
  const number = Number(value);
  return Number.isFinite(number) ? number : 0;
}

async function queryUsage(pool, input = {}, now = new Date()) {
  const range = validateRange(input.days);
  if (range.error) return range;
  const wanted = validateHost(input.host);
  if (wanted.error) return wanted;
  const to = dayOf(now);
  const from = addDays(to, -(range.days - 1));
  const host = wanted.host;
  const params = host ? [from, to, host] : [from, to];
  const hostFilter = host ? 'AND host = $3' : '';
  // `*` carries the day's distinct visitors across hosts, so an unfiltered series
  // does not count one person once per host.
  const visitorHost = host || '*';
  const visitorParams = [from, to, visitorHost];

  const dailyViews = await pool.query(
    `SELECT day::text AS day, SUM(views)::bigint AS views
     FROM usage_daily
     WHERE day >= $1::date AND day <= $2::date ${hostFilter}
     GROUP BY day ORDER BY day`,
    params,
  );
  const finalVisitors = await pool.query(
    `SELECT day::text AS day, SUM(visitors)::bigint AS visitors
     FROM usage_visitor_days
     WHERE day >= $1::date AND day <= $2::date AND host = $3
     GROUP BY day ORDER BY day`,
    visitorParams,
  );
  const liveVisitors = await pool.query(
    `SELECT u.day::text AS day, COUNT(*)::bigint AS visitors
     FROM usage_visitors u
     WHERE u.day >= $1::date AND u.day <= $2::date AND u.host = $3
       AND NOT EXISTS (
         SELECT 1 FROM usage_visitor_days d
         WHERE d.day = u.day AND d.source = u.source AND d.host = u.host
       )
     GROUP BY u.day ORDER BY u.day`,
    visitorParams,
  );
  const hosts = await pool.query(
    `SELECT host, SUM(views)::bigint AS views
     FROM usage_daily
     WHERE day >= $1::date AND day <= $2::date
     GROUP BY host ORDER BY views DESC, host`,
    [from, to],
  );
  const paths = await pool.query(
    `SELECT host, path, SUM(views)::bigint AS views
     FROM usage_daily
     WHERE day >= $1::date AND day <= $2::date ${hostFilter}
     GROUP BY host, path ORDER BY views DESC, host, path LIMIT ${MAX_LIST}`,
    params,
  );
  const members = await pool.query(
    `SELECT member_login AS login, SUM(views)::bigint AS views
     FROM usage_daily
     WHERE day >= $1::date AND day <= $2::date AND member_login <> '' ${hostFilter}
     GROUP BY member_login ORDER BY views DESC, member_login LIMIT ${MAX_LIST}`,
    params,
  );

  const viewsByDay = new Map(
    ((dailyViews && dailyViews.rows) || []).map((row) => [String(row.day), numberOrZero(row.views)]),
  );
  const visitorsByDay = new Map();
  for (const row of [
    ...((finalVisitors && finalVisitors.rows) || []),
    ...((liveVisitors && liveVisitors.rows) || []),
  ]) {
    const day = String(row.day);
    visitorsByDay.set(day, (visitorsByDay.get(day) || 0) + numberOrZero(row.visitors));
  }
  const days = [];
  for (let day = from; day <= to; day = addDays(day, 1)) {
    days.push({
      day,
      views: viewsByDay.get(day) || 0,
      visitors: visitorsByDay.get(day) || 0,
    });
  }

  return {
    from,
    to,
    days,
    hosts: ((hosts && hosts.rows) || []).map((row) => ({
      host: row.host,
      views: numberOrZero(row.views),
    })),
    paths: ((paths && paths.rows) || []).map((row) => ({
      host: row.host,
      path: row.path,
      views: numberOrZero(row.views),
    })),
    members: ((members && members.rows) || []).map((row) => ({
      login: row.login,
      views: numberOrZero(row.views),
    })),
  };
}

module.exports = {
  SOURCE_SITES,
  SOURCE_EDGE,
  RETENTION_DAYS,
  DEFAULT_RANGE_DAYS,
  MAX_RANGE_DAYS,
  MAX_LIST,
  MAX_PATH_LENGTH,
  VIEW_STATUSES,
  SCHEMA,
  ensureSchema,
  dayOf,
  addDays,
  normaliseHost,
  normalisePath,
  isOperatorPath,
  isRecordablePath,
  isPlatformHost,
  dailyKey,
  visitorHash,
  memberIdentity,
  ipIdentity,
  siteView,
  validateRange,
  validateHost,
  recordUsage,
  recordViews,
  recordPageView,
  createViewBuffer,
  forgetMember,
  finaliseUsage,
  queryUsage,
};
