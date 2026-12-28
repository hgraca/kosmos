// The Garage admin-v2 subset sites/storage.js and the seeder call, answered
// from the gateway's own state and mirrored into the object backend.
const crypto = require('node:crypto');
const { HttpError, validBucketName } = require('./store');

const BODY_LIMIT = 1024 * 1024;
const READ_ENDPOINTS = new Set(['ListBuckets', 'ListKeysInfo', 'GetBucketInfo', 'GetKeyInfo']);
const MUTATION_ENDPOINTS = new Set([
  'CreateBucket',
  'DeleteBucket',
  'UpdateBucket',
  'CreateKey',
  'DeleteKey',
  'AllowBucketKey',
  'AddBucketAlias',
]);

function sendText(res, status, text) {
  res.writeHead(status, { 'content-type': 'text/plain; charset=utf-8' });
  res.end(text);
}

function sendJson(res, status, value) {
  if (value === undefined || value === null) {
    res.writeHead(status);
    res.end();
    return;
  }
  const body = JSON.stringify(value);
  res.writeHead(status, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body) });
  res.end(body);
}

async function readJsonBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > BODY_LIMIT) throw new HttpError(413, 'the body is too large');
    chunks.push(chunk);
  }
  const text = Buffer.concat(chunks).toString('utf8');
  if (!text.trim()) return {};
  try {
    const parsed = JSON.parse(text);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {};
  } catch {
    throw new HttpError(400, 'the body is not json');
  }
}

function truthy(value) {
  return value === true || value === 'true' || value === '1';
}

// Garage's list endpoints take `limit` and an exclusive `offset` (the last id
// seen), which storage.js follows as a cursor.
function pageOf(items, params, idField) {
  const limitRaw = Number(params.limit);
  const limit = Number.isInteger(limitRaw) && limitRaw > 0 ? limitRaw : items.length;
  let start = 0;
  if (params.offset !== undefined && params.offset !== null && params.offset !== '') {
    const at = items.findIndex((item) => item[idField] === String(params.offset));
    if (at === -1) return [];
    start = at + 1;
  }
  return items.slice(start, start + limit);
}

function createAdminHandler({ config, store, upstream }) {
  async function handle(req, res, endpoint, params) {
    switch (endpoint) {
      case 'ListBuckets': {
        const buckets = store.listBuckets().map((bucket) => ({ id: bucket.id, globalAliases: [bucket.name] }));
        return sendJson(res, 200, pageOf(buckets, params, 'id'));
      }
      case 'ListKeysInfo': {
        const keys = store.listKeys().map((key) => ({
          accessKeyId: key.accessKeyId,
          name: key.name,
          expiration: key.expiration || null,
          buckets: store.grantsOf(key),
        }));
        return sendJson(res, 200, pageOf(keys, params, 'accessKeyId'));
      }
      case 'GetBucketInfo': {
        const bucket = params.id ? store.bucketById(params.id) : store.bucketByName(params.globalAlias);
        if (!bucket) throw new HttpError(404, 'no such bucket');
        const keys = [];
        for (const key of store.listKeys()) {
          const grant = key.grants[bucket.id];
          if (!grant) continue;
          const alias = key.aliases[bucket.id] ? [key.aliases[bucket.id]] : [];
          keys.push({
            accessKeyId: key.accessKeyId,
            name: key.name,
            permissions: { read: Boolean(grant.read), write: Boolean(grant.write) },
            bucketLocalAliases: alias,
            localAliases: alias,
          });
        }
        return sendJson(res, 200, {
          id: bucket.id,
          globalAliases: [bucket.name],
          keys,
          bytes: bucket.bytes,
          objects: bucket.objects,
          quotas: bucket.quotas || null,
        });
      }
      case 'CreateBucket': {
        const name = String(params.globalAlias || '');
        if (!validBucketName(name)) throw new HttpError(400, 'invalid bucket name');
        return store.adminLock(async () => {
          if (store.bucketByName(name)) throw new HttpError(400, `Bucket already exists: ${name}`);
          const created = await upstream.createBucket(name);
          let bucket;
          try {
            bucket = store.createBucket({ name, quotas: null, upstreamId: created.upstreamId });
          } catch (error) {
            await upstream.deleteBucket({ name, upstreamId: created.upstreamId }).catch(() => {});
            throw error;
          }
          sendJson(res, 200, { id: bucket.id, globalAliases: [bucket.name] });
        });
      }
      case 'DeleteBucket': {
        const bucket = store.bucketById(params.id);
        if (!bucket) throw new HttpError(404, 'no such bucket');
        return store.withBucketLock(bucket.id, () =>
          store.adminLock(async () => {
            const current = store.bucketById(bucket.id);
            if (!current) throw new HttpError(404, 'no such bucket');
            await upstream.deleteBucket(current);
            store.deleteBucket(current.id);
            sendJson(res, 204, null);
          }),
        );
      }
      case 'UpdateBucket': {
        const bucket = store.bucketById(params.id);
        if (!bucket) throw new HttpError(404, 'no such bucket');
        const quotas = params.quotas && typeof params.quotas === 'object' ? params.quotas : params;
        return store.adminLock(async () => {
          store.updateQuotas(bucket.id, quotas);
          sendJson(res, 200, { id: bucket.id, quotas: store.bucketById(bucket.id).quotas });
        });
      }
      case 'CreateKey': {
        const key = store.createKey({
          name: params.name,
          expiration: params.expiration,
          neverExpires: truthy(params.neverExpires),
        });
        return sendJson(res, 200, {
          accessKeyId: key.accessKeyId,
          secretAccessKey: key.secretAccessKey,
          name: key.name,
          expiration: key.expiration || null,
        });
      }
      case 'DeleteKey': {
        store.deleteKey(params.id);
        return sendJson(res, 204, null);
      }
      case 'GetKeyInfo': {
        const key = store.keyById(params.id);
        if (!key) throw new HttpError(404, 'no such key');
        const info = {
          accessKeyId: key.accessKeyId,
          name: key.name,
          expiration: key.expiration || null,
          buckets: store.grantsOf(key),
        };
        if (truthy(params.showSecretKey)) info.secretAccessKey = key.secretAccessKey;
        return sendJson(res, 200, info);
      }
      case 'AllowBucketKey': {
        const permissions = params.permissions && typeof params.permissions === 'object' ? params.permissions : {};
        store.setGrant(params.bucketId, params.accessKeyId, permissions);
        return sendJson(res, 200, {});
      }
      case 'AddBucketAlias': {
        store.setAlias(params.bucketId, params.accessKeyId, params.localAlias);
        return sendJson(res, 200, {});
      }
      default:
        throw new HttpError(404, 'unknown endpoint');
    }
  }

  async function serve(req, res) {
    const url = new URL(req.url, 'http://localhost');
    if (url.pathname === '/healthz') {
      try {
        await upstream.ready();
      } catch (error) {
        res.writeHead(503, { 'content-type': 'text/plain' });
        res.end(`not ready: ${error.message}`);
        return;
      }
      res.writeHead(200, { 'content-type': 'text/plain' });
      res.end('ok');
      return;
    }
    const endpoint = /^\/v2\/([A-Za-z]+)$/.exec(url.pathname);
    if (!endpoint) {
      sendText(res, 404, 'not found');
      return;
    }
    const offered = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
    const configured = config.adminToken;
    if (!configured) {
      sendText(res, 503, 'the administration token is not configured');
      return;
    }
    const digest = (value) => crypto.createHash('sha256').update(String(value)).digest();
    const same = crypto.timingSafeEqual(digest(offered), digest(configured));
    if (!same) {
      sendText(res, 401, 'not allowed');
      return;
    }
    const params = Object.fromEntries(url.searchParams.entries());
    try {
      const name = endpoint[1];
      if (MUTATION_ENDPOINTS.has(name) && req.method !== 'POST') {
        throw new HttpError(405, 'use POST');
      }
      if (!MUTATION_ENDPOINTS.has(name) && !READ_ENDPOINTS.has(name)) {
        throw new HttpError(404, 'unknown endpoint');
      }
      if (req.method === 'POST') {
        Object.assign(params, await readJsonBody(req));
      } else if (req.method !== 'GET') {
        throw new HttpError(405, 'use GET or POST');
      }
      await handle(req, res, name, params);
    } catch (error) {
      if (error instanceof HttpError && error.status && error.status !== 502) {
        sendText(res, error.status, error.message);
        return;
      }
      console.error(`[s3-gateway] admin ${endpoint[1]} failed: ${error.message}${error.detail ? `: ${error.detail}` : ''}`);
      if (error.status && error.status < 600) {
        sendText(res, error.status, error.detail ? `${error.message}: ${error.detail}` : error.message);
        return;
      }
      sendText(res, 502, 'the object store refused');
    }
  }

  return (req, res) => {
    serve(req, res).catch((error) => {
      console.error(`[s3-gateway] admin request failed: ${error.message}`);
      if (!res.headersSent) sendText(res, 500, 'the gateway failed');
      else res.end();
    });
  };
}

module.exports = { createAdminHandler };
