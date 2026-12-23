// Classifies page views from Traefik's OpenTelemetry access logs and aggregates
// them for the edge rollups; the portal receives the export on its internal port.
const {
  SOURCE_EDGE,
  VIEW_STATUSES,
  dayOf,
  normaliseHost,
  normalisePath,
  isRecordablePath,
  isPlatformHost,
  visitorHash,
  ipIdentity,
} = require('./usage');

const { DEFAULT_DOMAIN } = require('./hosts');
const MAX_KEYS_DEFAULT = 5000;
const MAX_PATHS_DEFAULT = 512;

const BOT_UA =
  /(?:googlebot|bingbot|bingpreview|duckduckbot|baiduspider|yandexbot|slurp|facebookexternalhit|twitterbot|applebot|semrushbot|ahrefsbot|mj12bot|petalbot|gptbot|claudebot|crawler|spider|curl\/|wget\/|python-requests|go-http-client|node-fetch|libwww-perl|postmanruntime)/i;
const ASSET_EXT =
  /\.(?:js|mjs|css|map|png|jpe?g|gif|svg|ico|webp|avif|woff2?|ttf|eot|otf|mp4|webm|mp3|ogg|pdf|txt|xml|json|webmanifest|wasm)$/i;
const NON_PAGE_PREFIXES = [
  '/api',
  '/apis',
  '/oauth2',
  '/realms',
  '/login',
  '/logout',
  '/sso',
  '/_astro',
  '/_next',
  '/_nuxt',
  '/healthz',
];

function isBotUserAgent(value) {
  const userAgent = String(value || '').trim();
  return !userAgent || BOT_UA.test(userAgent);
}

function isPageRequestPath(requestPath) {
  if (!isRecordablePath(requestPath)) return false;
  if (requestPath.length > MAX_PATHS_DEFAULT) return false;
  if (ASSET_EXT.test(requestPath)) return false;
  return !NON_PAGE_PREFIXES.some(
    (prefix) => requestPath === prefix || requestPath.startsWith(`${prefix}/`),
  );
}

// The hosts the sites server serves: the collector leaves them to it, so a
// portal or member-site view is counted once, not once per collector.
function sitesHostsFrom(options = {}) {
  const domain = options.domain || DEFAULT_DOMAIN;
  const hosts = new Set();
  for (const host of String(options.platformHosts || '').split(',')) {
    const clean = normaliseHost(host);
    if (clean) hosts.add(clean);
  }
  const addPair = (pair) => {
    if (!pair) return;
    const [owner, slug] = String(pair).split('=');
    const label = String(slug || owner || '').trim().toLowerCase();
    if (!label) return;
    const host = normaliseHost(`${label}.${domain}`);
    if (host) hosts.add(host);
  };
  for (const user of String(options.users || '').split(' ')) addPair(user);
  for (const org of String(options.orgs || '').split(' ')) addPair(org);
  return hosts;
}

function entryDay(entry) {
  const raw = entry.StartUTC || entry.time;
  const parsed = raw ? new Date(raw) : null;
  if (parsed && !Number.isNaN(parsed.getTime())) return dayOf(parsed);
  return dayOf();
}

// One Traefik access record is a page view only when a browser asked for HTML
// and got the page: nothing else in the log is a view.
function classifyAccessEntry(entry, options = {}) {
  if (!entry || typeof entry !== 'object') return null;
  if (String(entry.RequestMethod || '').toUpperCase() !== 'GET') return null;
  if (!VIEW_STATUSES.has(Number(entry.DownstreamStatus))) return null;
  if (!/text\/html/i.test(String(entry.request_Accept || ''))) return null;
  if (isBotUserAgent(entry['request_User-Agent'])) return null;
  const domain = options.domain || DEFAULT_DOMAIN;
  const servedHosts = options.servedHosts;
  const host = normaliseHost(entry.RequestHost);
  if (!host || !isPlatformHost(host, domain)) return null;
  if (servedHosts && servedHosts.has(host)) return null;
  const requestPath = normalisePath(entry.RequestPath);
  if (!isPageRequestPath(requestPath)) return null;
  return {
    day: entryDay(entry),
    host,
    path: requestPath,
    clientIp: String(entry.ClientHost || '').trim(),
  };
}

function classifyLogBody(body, options = {}) {
  const text = String(body || '').trim();
  if (!text.startsWith('{')) return null;
  try {
    return classifyAccessEntry(JSON.parse(text), options);
  } catch {
    return null;
  }
}

// Minimal protobuf wire reader for the OTLP Logs export Traefik posts.
function nextVarint(buffer, state) {
  let value = 0n;
  let shift = 0n;
  for (let i = 0; i < 10; i += 1) {
    if (state.at >= buffer.length) throw new Error('truncated varint');
    const byte = buffer[state.at];
    state.at += 1;
    value |= BigInt(byte & 0x7f) << shift;
    if ((byte & 0x80) === 0) return value;
    shift += 7n;
  }
  throw new Error('varint too long');
}

function readField(buffer, state) {
  const key = Number(nextVarint(buffer, state));
  const field = key >>> 3;
  const wire = key & 7;
  if (wire === 0) {
    nextVarint(buffer, state);
    return { field, wire, value: null };
  }
  if (wire === 1) {
    state.at += 8;
    if (state.at > buffer.length) throw new Error('truncated field');
    return { field, wire, value: null };
  }
  if (wire === 2) {
    const length = Number(nextVarint(buffer, state));
    const end = state.at + length;
    if (end > buffer.length) throw new Error('truncated field');
    const value = buffer.subarray(state.at, end);
    state.at = end;
    return { field, wire, value };
  }
  if (wire === 5) {
    state.at += 4;
    if (state.at > buffer.length) throw new Error('truncated field');
    return { field, wire, value: null };
  }
  throw new Error(`unsupported wire type ${wire}`);
}

function walkFields(buffer, visit) {
  const state = { at: 0 };
  while (state.at < buffer.length) {
    visit(readField(buffer, state));
  }
}

// The LogRecord body is an AnyValue whose string_value holds the JSON row.
function bodyOfRecord(record) {
  let text = '';
  walkFields(record, (field) => {
    if (field.field !== 5 || field.wire !== 2) return;
    walkFields(field.value, (part) => {
      if (part.field === 1 && part.wire === 2) text = part.value.toString('utf8');
    });
  });
  return text;
}

function decodeOtlpLogs(buffer) {
  const bodies = [];
  if (!buffer || !buffer.length) return bodies;
  walkFields(buffer, (resourceLogs) => {
    if (resourceLogs.field !== 1 || resourceLogs.wire !== 2) return;
    walkFields(resourceLogs.value, (scopeLogs) => {
      if (scopeLogs.field !== 2 || scopeLogs.wire !== 2) return;
      walkFields(scopeLogs.value, (record) => {
        if (record.field !== 2 || record.wire !== 2) return;
        const text = bodyOfRecord(record.value);
        if (text) bodies.push(text);
      });
    });
  });
  return bodies;
}

function createAggregator(options = {}) {
  const secret = options.secret || '';
  const maxKeys = Number(options.maxKeys) > 0 ? Number(options.maxKeys) : MAX_KEYS_DEFAULT;
  const daily = new Map();
  const visitors = new Map();
  const dayVisitors = new Map();

  function bucketFor(day, host, requestPath) {
    const exact = `${day}\t${host}\t${requestPath}`;
    const existing = daily.get(exact);
    if (existing) return existing;
    if (daily.size < maxKeys) {
      const created = { day, host, path: requestPath, views: 0 };
      daily.set(exact, created);
      return created;
    }
    const other = `${day}\t${host}\t(other)`;
    let overflow = daily.get(other);
    if (!overflow) {
      overflow = { day, host, path: '(other)', views: 0 };
      daily.set(other, overflow);
    }
    return overflow;
  }

  function visitorSet(day, host) {
    const key = `${day}\t${host}`;
    let bucket = visitors.get(key);
    if (!bucket) {
      bucket = { day, host, hashes: new Set() };
      visitors.set(key, bucket);
    }
    return bucket;
  }

  function dayVisitorSet(day) {
    let bucket = dayVisitors.get(day);
    if (!bucket) {
      bucket = { day, hashes: new Set() };
      dayVisitors.set(day, bucket);
    }
    return bucket;
  }

  function hashesFull(bucket, hash) {
    return bucket.hashes.size >= maxKeys && !bucket.hashes.has(hash);
  }

  // A full visitor set refuses the view instead of dropping the hash: the
  // caller flushes the window, freeing the set, and adds the view again.
  function add(view) {
    if (!view || !view.day || !view.host || !view.path) return false;
    const hash = visitorHash(secret, view.day, ipIdentity(view.clientIp));
    if (hash) {
      const hostBucket = visitorSet(view.day, view.host);
      const dayBucket = dayVisitorSet(view.day);
      if (hashesFull(hostBucket, hash) || hashesFull(dayBucket, hash)) return false;
    }
    bucketFor(view.day, view.host, view.path).views += 1;
    if (hash) {
      visitorSet(view.day, view.host).hashes.add(hash);
      dayVisitorSet(view.day).hashes.add(hash);
    }
    return true;
  }

  function take() {
    const batch = {
      daily: [...daily.values()].map((row) => ({
        day: row.day,
        source: SOURCE_EDGE,
        host: row.host,
        path: row.path,
        memberLogin: '',
        views: row.views,
      })),
      visitors: [],
    };
    for (const bucket of visitors.values()) {
      for (const hash of bucket.hashes) {
        batch.visitors.push({
          day: bucket.day,
          source: SOURCE_EDGE,
          host: bucket.host,
          visitorHash: hash,
        });
      }
    }
    for (const bucket of dayVisitors.values()) {
      for (const hash of bucket.hashes) {
        batch.visitors.push({
          day: bucket.day,
          source: SOURCE_EDGE,
          host: '*',
          visitorHash: hash,
        });
      }
    }
    daily.clear();
    visitors.clear();
    dayVisitors.clear();
    return batch;
  }

  // Puts a failed batch back losslessly, so a database hiccup does not lose the
  // window; the set may sit above the cap and makes the caller flush first.
  function merge(batch) {
    if (!batch) return;
    for (const row of batch.daily || []) {
      const bucket = bucketFor(row.day, row.host, row.path);
      bucket.views += Number(row.views) || 0;
    }
    for (const row of batch.visitors || []) {
      dayVisitorSet(row.day).hashes.add(row.visitorHash);
      if (row.host === '*') continue;
      visitorSet(row.day, row.host).hashes.add(row.visitorHash);
    }
  }

  return {
    add,
    take,
    merge,
    // True while a visitor set is at its cap: the caller must flush first.
    get full() {
      for (const bucket of visitors.values()) {
        if (bucket.hashes.size >= maxKeys) return true;
      }
      for (const bucket of dayVisitors.values()) {
        if (bucket.hashes.size >= maxKeys) return true;
      }
      return false;
    },
    get size() {
      return daily.size;
    },
    get visitorSets() {
      return visitors.size;
    },
  };
}

module.exports = {
  DEFAULT_DOMAIN,
  MAX_KEYS_DEFAULT,
  isBotUserAgent,
  isPageRequestPath,
  sitesHostsFrom,
  classifyAccessEntry,
  classifyLogBody,
  decodeOtlpLogs,
  createAggregator,
};
