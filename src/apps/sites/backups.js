// The environment's backups bucket: listing snapshots (and, for a page, not
// more). The backup runner owns writing snapshots, deleting and restoring; the
// portal reads the bucket directly with the environment's S3 key (the backup-s3
// Secret) so the backoffice shows what is really there. Local and demo have no
// bucket. Listings are delimited: a snapshot's objects/ tree is one prefix, so
// the listing never walks every object.
const { signV4, objectPath } = require('./s3');

const STAMP = /^\d{8}T\d{6}Z$/;

function validStamp(value) {
  return STAMP.test(String(value || ''));
}

function configured(env = process.env) {
  return Boolean(
    env.BACKUP_S3_BUCKET &&
      env.BACKUP_S3_ACCESS_KEY &&
      env.BACKUP_S3_SECRET_KEY &&
      env.TALOS_CLOUD_ENV,
  );
}

function settings(env = process.env) {
  return {
    bucket: env.BACKUP_S3_BUCKET || '',
    endpoint: env.BACKUP_S3_ENDPOINT || 'nbg1.your-objectstorage.com',
    region: env.BACKUP_S3_REGION || 'nbg1',
    accessKeyId: env.BACKUP_S3_ACCESS_KEY || '',
    secretAccessKey: env.BACKUP_S3_SECRET_KEY || '',
    prefix: env.TALOS_CLOUD_ENV || '',
  };
}

// Path-style on the environment's Object Storage: path is /<bucket>/<key> for
// an object, /<bucket> for a bucket query (list-type=2).
async function s3(opts, method, { key = '', query = '', body, fetchImpl = fetch } = {}) {
  const base = new URL(`https://${opts.endpoint}`);
  const path = key ? objectPath(opts.bucket, key) : `/${opts.bucket}`;
  const payload = body === undefined ? Buffer.alloc(0) : Buffer.from(body);
  const headers = signV4({
    method,
    host: base.host,
    path,
    query,
    payload,
    region: opts.region,
    accessKeyId: opts.accessKeyId,
    secretAccessKey: opts.secretAccessKey,
  });
  const target = `${base.protocol}//${base.host}${path}${query ? `?${query}` : ''}`;
  const answer = await fetchImpl(target, {
    method,
    headers,
    ...(method === 'PUT' || method === 'POST' || method === 'DELETE' ? { body: payload } : {}),
  });
  return answer;
}

function tags(xml, tag) {
  const found = [];
  const pattern = new RegExp(`<${tag}>([\\s\\S]*?)</${tag}>`, 'g');
  let match;
  while ((match = pattern.exec(xml)) !== null) found.push(match[1]);
  return found;
}

function unescapeXml(value) {
  return value
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&');
}

function rfc3986(value) {
  // SigV4 canonical query encoding: encodeURIComponent leaves !'()* alone.
  return encodeURIComponent(String(value)).replace(/[!'()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
}

function canonicalQuery(params) {
  // SigV4 signs the query sorted by parameter name, RFC 3986 encoded.
  return Object.keys(params)
    .sort()
    .map((name) => `${rfc3986(name)}=${rfc3986(params[name])}`)
    .join('&');
}

// A delimited listing: the files directly under the prefix and the sub-prefixes.
// Delimited means a snapshot's objects/ tree is one prefix, never scanned.
async function listDelimited(opts, prefix, fetchImpl = fetch) {
  const files = [];
  const prefixes = [];
  let token = '';
  for (let page = 0; page < 100; page += 1) {
    const params = { 'list-type': '2', 'max-keys': '1000', delimiter: '/', prefix };
    if (token) params['continuation-token'] = token;
    const answer = await s3(opts, 'GET', { query: canonicalQuery(params), fetchImpl });
    const xml = await answer.text();
    if (!answer.ok) {
      throw new Error(`the backups bucket answered ${answer.status}`);
    }
    for (const entry of tags(xml, 'Contents')) {
      const key = tags(entry, 'Key')[0] || '';
      const size = Number(tags(entry, 'Size')[0] || 0);
      if (key) files.push({ key: unescapeXml(key), size });
    }
    for (const entry of tags(xml, 'CommonPrefixes')) {
      const value = tags(entry, 'Prefix')[0] || '';
      if (value) prefixes.push(unescapeXml(value));
    }
    if (tags(xml, 'IsTruncated')[0] !== 'true') return { files, prefixes };
    token = unescapeXml(tags(xml, 'NextContinuationToken')[0] || '');
    if (!token) throw new Error('the backups bucket truncated the listing without a token');
  }
  throw new Error('the backups bucket listing did not end');
}

async function listSnapshots(env = process.env, fetchImpl = fetch) {
  const opts = settings(env);
  const top = await listDelimited(opts, `${opts.prefix}/`, fetchImpl);
  const snapshots = [];
  for (const prefix of top.prefixes) {
    const stamp = prefix.slice(`${opts.prefix}/`.length).replace(/\/$/, '');
    if (!validStamp(stamp)) continue;
    const inside = await listDelimited(opts, prefix, fetchImpl);
    const size = inside.files.reduce((total, file) => total + file.size, 0);
    const complete = inside.files.some((file) => file.key === `${prefix}COMPLETE`);
    const objects = inside.prefixes.some((sub) => sub === `${prefix}objects/`);
    const answer = await s3(opts, 'GET', { key: `${prefix}MANIFEST`, fetchImpl });
    const manifest = answer.ok ? await answer.text() : '';
    snapshots.push({
      stamp,
      size,
      objects,
      complete,
      manifest: String(manifest).slice(0, 4000),
    });
  }
  snapshots.sort((a, b) => (a.stamp < b.stamp ? 1 : -1));
  return snapshots;
}

module.exports = { STAMP, validStamp, configured, settings, listDelimited, listSnapshots, canonicalQuery };
