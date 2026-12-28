// The member-facing S3 data path. A member request is authenticated with the
// credential the gateway minted, mapped to its bucket (by global name or the
// credential's local alias), checked against the grant, expiry and quota
// policy, and forwarded to the backend under the gateway's own credential.
const { HttpError } = require('./store');
const {
  sha256Hex,
  canonicalQuery,
  parseAuthorization,
  verifySignature,
  validPayloadHash,
} = require('./sigv4');

const HOP_BY_HOP = new Set([
  'connection',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
]);
const AUTH_HEADERS = new Set(['authorization', 'host', 'x-amz-date', 'x-amz-content-sha256']);
// Access-control headers would let a write grant change backend ACLs; they are
// refused before any request reaches the backend credential.
const FORBIDDEN_HEADERS = [
  'x-amz-acl',
  'x-amz-grant-read',
  'x-amz-grant-write',
  'x-amz-grant-read-acp',
  'x-amz-grant-write-acp',
  'x-amz-grant-full-control',
  'x-amz-object-ownership',
];
const BODY_LIMIT = 4 * 1024 * 1024;
// Bucket and object administration subresources need the backend's operator
// credential in ways a member grant does not cover; they are refused.
const CONTROL_SUBRESOURCES = new Set([
  'acl',
  'policy',
  'lifecycle',
  'website',
  'versioning',
  'cors',
  'logging',
  'notification',
  'replication',
  'encryption',
  'tagging',
  'object-lock',
  'ownershipControls',
  'publicAccessBlock',
  'accelerate',
  'requestPayment',
  'inventory',
  'metrics',
  'analytics',
  'intelligent-tiering',
  'legal-hold',
  'retention',
  'torrent',
  'restore',
  'select',
]);

function hasDotSegments(key) {
  return String(key).split('/').some((segment) => segment === '.' || segment === '..');
}

function escapeXml(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function sendError(res, status, code, message) {
  if (res.headersSent) {
    res.end();
    return;
  }
  const body = `<?xml version="1.0" encoding="UTF-8"?>\n<Error><Code>${code}</Code><Message>${escapeXml(message)}</Message></Error>`;
  res.writeHead(status, { 'content-type': 'application/xml', 'content-length': Buffer.byteLength(body) });
  res.end(body);
}

function decodeSegment(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    return null;
  }
}

function encodeKeyPath(key) {
  return String(key)
    .split('/')
    .map((part) => encodeURIComponent(part).replace(/[!'()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`))
    .join('/');
}

function upstreamObjectPath(bucketName, key) {
  return `/${encodeURIComponent(bucketName)}/${encodeKeyPath(key)}`;
}

function queryPairs(rawQuery) {
  if (!rawQuery) return [];
  return rawQuery
    .split('&')
    .filter(Boolean)
    .map((pair) => {
      const at = pair.indexOf('=');
      if (at === -1) return { key: decodeSegment(pair) || pair, value: '' };
      return { key: decodeSegment(pair.slice(0, at)) || pair.slice(0, at), value: decodeSegment(pair.slice(at + 1)) || '' };
    });
}

function queryHas(rawQuery, name) {
  return queryPairs(rawQuery).some((pair) => pair.key === name);
}

function queryValue(rawQuery, name) {
  const found = queryPairs(rawQuery).find((pair) => pair.key === name);
  return found ? found.value : '';
}

async function readBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > BODY_LIMIT) throw new HttpError(413, 'the request body is too large');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

function baseHeaders(req) {
  const headers = {};
  for (const [name, value] of Object.entries(req.headers)) {
    const lower = name.toLowerCase();
    if (HOP_BY_HOP.has(lower) || AUTH_HEADERS.has(lower)) continue;
    if (value === undefined) continue;
    headers[lower] = Array.isArray(value) ? value.join(',') : String(value);
  }
  return headers;
}

function xmlUnescape(value) {
  return String(value)
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, '&');
}

function grepAll(text, pattern) {
  const found = [];
  let match;
  while ((match = pattern.exec(text)) !== null) found.push(match[1]);
  return found;
}

function quotaBreach(bucket, { bytes, objects }) {
  const quota = bucket.quotas;
  if (!quota) return null;
  if (quota.maxSize && bytes > quota.maxSize) return 'the bucket quota would be exceeded';
  if (quota.maxObjects !== null && quota.maxObjects !== undefined && objects > quota.maxObjects) {
    return 'the bucket object quota would be exceeded';
  }
  return null;
}

function createS3Handler({ store, upstream }) {
  async function authenticate(req, rawPath, rawQuery) {
    if (queryHas(rawQuery, 'X-Amz-Signature')) {
      throw Object.assign(new Error('presigned requests are not supported'), { s3Status: 403, s3Code: 'AccessDenied' });
    }
    const payloadHeader = req.headers['x-amz-content-sha256'];
    if (req.headers['x-amz-decoded-content-length'] || String(payloadHeader || '').startsWith('STREAMING-')) {
      throw Object.assign(new Error('chunked streaming payloads are not supported'), { s3Status: 400, s3Code: 'NotImplemented' });
    }
    const parsed = parseAuthorization(req.headers.authorization);
    if (!parsed) {
      throw Object.assign(new Error('missing or malformed authentication'), { s3Status: 403, s3Code: 'AccessDenied' });
    }
    const key = store.keyById(parsed.accessKeyId);
    if (!key) {
      throw Object.assign(new Error('unknown access key'), { s3Status: 403, s3Code: 'InvalidAccessKeyId' });
    }
    if (key.expiration && Date.parse(key.expiration) <= Date.now()) {
      throw Object.assign(new Error('the credential has expired'), { s3Status: 403, s3Code: 'AccessDenied' });
    }
    let payloadHash = payloadHeader;
    if (payloadHash === undefined) {
      const length = Number(req.headers['content-length'] || 0);
      if (length > 0) {
        throw Object.assign(new Error('x-amz-content-sha256 is required'), { s3Status: 400, s3Code: 'InvalidRequest' });
      }
      payloadHash = sha256Hex('');
    }
    if (!validPayloadHash(payloadHash)) {
      throw Object.assign(new Error('x-amz-content-sha256 is malformed'), { s3Status: 400, s3Code: 'InvalidArgument' });
    }
    const valid = verifySignature({
      method: req.method,
      path: rawPath,
      query: canonicalQuery(rawQuery),
      headers: req.headers,
      parsed,
      payloadHash,
      secretAccessKey: key.secretAccessKey,
    });
    if (!valid) {
      throw Object.assign(new Error('the request signature does not match'), { s3Status: 403, s3Code: 'SignatureDoesNotMatch' });
    }
    return { key, payloadHash };
  }

  function resolveBucket(segment, key) {
    for (const [bucketId, alias] of Object.entries(key.aliases || {})) {
      if (alias !== segment) continue;
      const bucket = store.bucketById(bucketId);
      if (bucket && key.grants[bucket.id]) return { bucket, grant: key.grants[bucket.id] };
    }
    const bucket = store.bucketByName(segment);
    if (bucket) {
      if (key.grants[bucket.id]) return { bucket, grant: key.grants[bucket.id] };
      return { bucket: null, denied: true };
    }
    return null;
  }

  async function forward(req, res, { method, path, query, headers, body = null, stream = false, payloadHash, capture = false }) {
    const outgoing = { ...headers };
    if (body !== null) outgoing['content-length'] = String(body.length);
    const { response } = await upstream.sendSigned({
      method,
      path,
      query: canonicalQuery(query),
      headers: outgoing,
      payloadHash,
      body,
      streamIn: stream ? req : null,
    });
    const responseHeaders = {};
    for (const [name, value] of Object.entries(response.headers)) {
      if (HOP_BY_HOP.has(name.toLowerCase()) || value === undefined) continue;
      responseHeaders[name] = value;
    }
    res.writeHead(response.statusCode, responseHeaders);
    if (method === 'HEAD') {
      response.resume();
      await new Promise((resolve) => response.on('end', resolve));
      res.end();
      return { status: response.statusCode };
    }
    if (capture) {
      const chunks = [];
      await new Promise((resolve, reject) => {
        response.on('error', reject);
        response.on('data', (chunk) => {
          chunks.push(chunk);
          res.write(chunk);
        });
        response.on('end', resolve);
      }).catch(() => {
        res.destroy();
      });
      res.end();
      return { status: response.statusCode, body: Buffer.concat(chunks).toString('utf8') };
    }
    await new Promise((resolve, reject) => {
      response.on('error', reject);
      response.on('end', resolve);
      response.pipe(res);
    }).catch(() => {
      res.destroy();
    });
    return { status: response.statusCode };
  }

  async function headUpstream(bucket, keyOrPath, { path = null } = {}) {
    const objectPath = path || upstreamObjectPath(bucket.name, keyOrPath);
    const answer = await upstream.bufferedRequest({
      method: 'HEAD',
      path: objectPath,
      payloadHash: sha256Hex(''),
    });
    if (answer.status === 200) {
      const length = Number(answer.headers['content-length']);
      return { exists: true, size: Number.isFinite(length) && length >= 0 ? length : 0 };
    }
    if (answer.status === 404) return { exists: false, size: 0 };
    throw new HttpError(502, `the object store answered ${answer.status} reading ${objectPath}`);
  }

  function resolveCopySource(key, raw) {
    const sourcePath = String(raw).split('?')[0];
    const trimmed = sourcePath.startsWith('/') ? sourcePath.slice(1) : sourcePath;
    const slash = trimmed.indexOf('/');
    if (slash <= 0) {
      return { error: { status: 400, code: 'InvalidArgument', message: 'the copy source is malformed' } };
    }
    const sourceSegment = decodeSegment(trimmed.slice(0, slash));
    const rawKeyPath = trimmed.slice(slash + 1);
    if (!rawKeyPath) {
      return { error: { status: 400, code: 'InvalidArgument', message: 'the copy source has no key' } };
    }
    let decodedKey;
    try {
      decodedKey = decodeURIComponent(rawKeyPath);
    } catch {
      return { error: { status: 400, code: 'InvalidArgument', message: 'the copy source key is malformed' } };
    }
    if (!decodedKey || decodedKey.split('/').some((segment) => segment === '.' || segment === '..' || segment === '')) {
      return { error: { status: 400, code: 'InvalidArgument', message: 'the copy source key has invalid segments' } };
    }
    const resolved = sourceSegment ? resolveBucket(sourceSegment, key) : null;
    if (!resolved || !resolved.bucket || !resolved.grant.read) {
      return { error: { status: 403, code: 'AccessDenied', message: 'this credential cannot read the copy source' } };
    }
    return { path: `/${encodeURIComponent(resolved.bucket.name)}/${encodeKeyPath(decodedKey)}` };
  }

  async function listBuckets(res, key) {
    const buckets = store
      .listBuckets()
      .filter((bucket) => key.grants[bucket.id] && key.grants[bucket.id].read)
      .map(
        (bucket) =>
          `<Bucket><Name>${escapeXml(bucket.name)}</Name><CreationDate>${escapeXml(bucket.createdAt)}</CreationDate></Bucket>`,
      )
      .join('');
    const body =
      `<?xml version="1.0" encoding="UTF-8"?>` +
      `<ListAllMyBucketsResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">` +
      `<Owner><ID>s3-gateway</ID><DisplayName>s3-gateway</DisplayName></Owner>` +
      `<Buckets>${buckets}</Buckets></ListAllMyBucketsResult>`;
    res.writeHead(200, { 'content-type': 'application/xml', 'content-length': Buffer.byteLength(body) });
    res.end(body);
  }

  async function handle(req, res) {
    const raw = req.url || '/';
    const mark = raw.indexOf('?');
    const rawPath = mark === -1 ? raw : raw.slice(0, mark);
    const rawQuery = mark === -1 ? '' : raw.slice(mark + 1);
    const method = req.method.toUpperCase();

    let auth;
    try {
      auth = await authenticate(req, rawPath, rawQuery);
    } catch (error) {
      sendError(res, error.s3Status || 403, error.s3Code || 'AccessDenied', error.message);
      return;
    }
    const { key, payloadHash } = auth;
    if (!['GET', 'HEAD', 'PUT', 'POST', 'DELETE'].includes(method)) {
      sendError(res, 405, 'MethodNotAllowed', 'that method is not supported');
      return;
    }
    if (FORBIDDEN_HEADERS.some((name) => req.headers[name] !== undefined)) {
      sendError(res, 403, 'AccessDenied', 'access-control headers are not supported');
      return;
    }

    if (rawPath === '/' || rawPath === '') {
      if (method !== 'GET') {
        sendError(res, 400, 'InvalidRequest', 'only ListBuckets is served at the service root');
        return;
      }
      await listBuckets(res, key);
      return;
    }

    const trimmed = rawPath.startsWith('/') ? rawPath.slice(1) : rawPath;
    const slash = trimmed.indexOf('/');
    const segmentRaw = slash === -1 ? trimmed : trimmed.slice(0, slash);
    const rest = slash === -1 ? '' : trimmed.slice(slash);
    const segment = decodeSegment(segmentRaw);
    if (!segment) {
      sendError(res, 400, 'InvalidRequest', 'that is not a bucket name');
      return;
    }
    const resolved = resolveBucket(segment, key);
    if (!resolved || (resolved.denied && !resolved.bucket)) {
      sendError(res, 403, 'AccessDenied', 'this credential cannot reach that bucket');
      return;
    }
    const { bucket, grant } = resolved;
    const needsWrite = method === 'PUT' || method === 'POST' || method === 'DELETE';
    if (needsWrite && !grant.write) {
      sendError(res, 403, 'AccessDenied', 'this credential may not write to that bucket');
      return;
    }
    if (!needsWrite && !grant.read) {
      sendError(res, 403, 'AccessDenied', 'this credential may not read that bucket');
      return;
    }

    if (queryPairs(rawQuery).some((pair) => CONTROL_SUBRESOURCES.has(pair.key))) {
      sendError(res, 403, 'AccessDenied', 'that S3 subresource is not supported');
      return;
    }

    const basePath = `/${encodeURIComponent(bucket.name)}`;
    const headers = baseHeaders(req);

    if (rest === '' || rest === '/') {
      if (method === 'POST' && queryHas(rawQuery, 'delete')) {
        // Batch DeleteObjects is a bucket-level POST; it falls through below.
      } else if (method === 'PUT' || method === 'POST' || method === 'DELETE') {
        sendError(res, 403, 'AccessDenied', 'buckets are administered through the administration API');
        return;
      } else {
        try {
          await forward(req, res, {
            method,
            path: basePath,
            query: rawQuery,
            headers,
            payloadHash,
            stream: false,
          });
        } catch (error) {
          sendError(res, error.status || 502, error.code || 'InternalError', error.message);
        }
        return;
      }
    }

    const objectPathRaw = `${basePath}${rest}`;
    const objectKey = (() => {
      try {
        return rest.slice(1)
          .split('/')
          .map((part) => decodeURIComponent(part))
          .join('/');
      } catch {
        return null;
      }
    })();
    if (objectKey === null) {
      sendError(res, 400, 'InvalidRequest', 'the object key is malformed');
      return;
    }
    // Dot segments travel verbatim in the signed path but are removed by URL
    // parsers; refusing them here keeps the signed path the sent one.
    if (hasDotSegments(objectKey)) {
      sendError(res, 400, 'InvalidArgument', 'object keys may not contain dot segments');
      return;
    }

    try {
      if (method === 'POST' && queryHas(rawQuery, 'delete')) {
        const body = await readBody(req);
        if (/<Quiet>\s*true\s*<\/Quiet>/i.test(body.toString('utf8'))) {
          sendError(res, 501, 'NotImplemented', 'quiet DeleteObjects is not supported');
          return;
        }
        // encoding-type only shapes the response; request keys stay as XML text.
        const keys = [
          ...new Set(grepAll(body.toString('utf8'), /<Key>([\s\S]*?)<\/Key>/g).map(xmlUnescape)),
        ];
        if (keys.some((each) => !each || hasDotSegments(each))) {
          sendError(res, 400, 'InvalidArgument', 'object keys may not contain dot segments');
          return;
        }
        await store.withBucketLock(bucket.id, async () => {
          const probed = new Map();
          for (const each of keys) {
            const head = await headUpstream(bucket, each);
            probed.set(each, head.exists ? head.size : null);
          }
          const answer = await forward(req, res, {
            method,
            path: objectPathRaw,
            query: rawQuery,
            headers,
            body,
            payloadHash,
            capture: true,
          });
          if (answer.status >= 200 && answer.status < 300) {
            // DeleteObjects answers 200 with per-key <Deleted> or <Error>;
            // only objects the store reports deleted leave the counters.
            const deleted = new Set();
            for (const block of grepAll(answer.body || '', /<Deleted>([\s\S]*?)<\/Deleted>/g)) {
              const match = /<Key>([\s\S]*?)<\/Key>/.exec(block);
              if (!match) continue;
              const unescaped = xmlUnescape(match[1]);
              deleted.add(queryHas(rawQuery, 'encoding-type') ? decodeSegment(unescaped) || unescaped : unescaped);
            }
            let freedBytes = 0;
            let freedObjects = 0;
            for (const each of keys) {
              if (!deleted.has(each)) continue;
              const size = probed.get(each);
              if (size !== null && size !== undefined) {
                freedBytes += size;
                freedObjects += 1;
              }
            }
            store.addUsage(bucket.id, { bytes: -freedBytes, objects: -freedObjects });
          }
        });
        return;
      }

      if (method === 'POST' && queryHas(rawQuery, 'uploadId')) {
        const body = await readBody(req);
        const uploadId = queryValue(rawQuery, 'uploadId');
        await store.withBucketLock(bucket.id, async () => {
          const parts = await upstream.bufferedRequest({
            method: 'GET',
            path: objectPathRaw,
            query: `uploadId=${encodeURIComponent(uploadId)}`,
            payloadHash: sha256Hex(''),
          });
          if (parts.status !== 200) {
            sendError(res, 502, 'InternalError', 'the object store could not size the upload');
            return;
          }
          const sizes = new Map();
          for (const block of grepAll(parts.body.toString('utf8'), /<Part>([\s\S]*?)<\/Part>/g)) {
            const number = /<PartNumber>(\d+)<\/PartNumber>/.exec(block);
            const size = /<Size>(\d+)<\/Size>/.exec(block);
            if (number && size) sizes.set(Number(number[1]), Number(size[1]));
          }
          const wantedParts = [
            ...new Set(
              [...body.toString('utf8').matchAll(/<PartNumber>(\d+)<\/PartNumber>/g)].map((match) =>
                Number(match[1]),
              ),
            ),
          ];
          if (wantedParts.length === 0) {
            sendError(res, 400, 'MalformedXML', 'the completion lists no parts');
            return;
          }
          const total = wantedParts.reduce((sum, number) => sum + (sizes.get(number) || 0), 0);
          const previous = await headUpstream(bucket, objectKey);
          const pending = store.pendingBytes(bucket.id);
          const thisPending = store.uploadBytes(bucket.id, uploadId);
          const breach = quotaBreach(bucket, {
            bytes: bucket.bytes + pending - thisPending - (previous.exists ? previous.size : 0) + total,
            objects: bucket.objects + (previous.exists ? 0 : 1),
          });
          if (breach) {
            sendError(res, 403, 'QuotaExceeded', breach);
            return;
          }
          const answer = await forward(req, res, {
            method,
            path: objectPathRaw,
            query: rawQuery,
            headers,
            body,
            payloadHash,
          });
          if (answer.status >= 200 && answer.status < 300) {
            store.addUsage(bucket.id, {
              bytes: total - (previous.exists ? previous.size : 0),
              objects: previous.exists ? 0 : 1,
            });
            store.clearUpload(bucket.id, uploadId);
          }
        });
        return;
      }

      if (method === 'PUT' && req.headers['x-amz-copy-source'] && !queryHas(rawQuery, 'uploadId')) {
        const rewrittenSource = resolveCopySource(key, req.headers['x-amz-copy-source']);
        if (rewrittenSource.error) {
          sendError(res, rewrittenSource.error.status, rewrittenSource.error.code, rewrittenSource.error.message);
          return;
        }
        const sourceFullPath = rewrittenSource.path;
        await store.withBucketLock(bucket.id, async () => {
          const sourceHead = await upstream.bufferedRequest({
            method: 'HEAD',
            path: sourceFullPath,
            payloadHash: sha256Hex(''),
          });
          if (sourceHead.status === 404) {
            sendError(res, 404, 'NoSuchKey', 'the copy source does not exist');
            return;
          }
          if (sourceHead.status !== 200) {
            sendError(res, 502, 'InternalError', `the object store answered ${sourceHead.status} reading the copy source`);
            return;
          }
          const size = Number(sourceHead.headers['content-length'] || 0);
          const previous = await headUpstream(bucket, objectKey);
          const pending = store.pendingBytes(bucket.id);
          const breach = quotaBreach(bucket, {
            bytes: bucket.bytes + pending - (previous.exists ? previous.size : 0) + size,
            objects: bucket.objects + (previous.exists ? 0 : 1),
          });
          if (breach) {
            sendError(res, 403, 'QuotaExceeded', breach);
            return;
          }
          const answer = await forward(req, res, {
            method,
            path: objectPathRaw,
            query: rawQuery,
            headers: { ...headers, 'x-amz-copy-source': sourceFullPath },
            payloadHash,
          });
          if (answer.status >= 200 && answer.status < 300) {
            // A concurrent write to the source between the HEAD and the copy
            // can change the size: charge what actually landed.
            let charged = size;
            try {
              const landed = await headUpstream(bucket, objectKey);
              if (landed.exists) charged = landed.size;
            } catch (_) {
              // the copy is done; fall back to the size the check approved
            }
            store.addUsage(bucket.id, {
              bytes: charged - (previous.exists ? previous.size : 0),
              objects: previous.exists ? 0 : 1,
            });
          }
        });
        return;
      }

      if (method === 'PUT' && !queryHas(rawQuery, 'uploadId')) {
        const declared = req.headers['content-length'];
        if (declared === undefined) {
          sendError(res, 411, 'MissingContentLength', 'a PutObject request must carry Content-Length');
          return;
        }
        const size = Number(declared);
        if (!Number.isInteger(size) || size < 0) {
          sendError(res, 400, 'InvalidArgument', 'Content-Length is malformed');
          return;
        }
        await store.withBucketLock(bucket.id, async () => {
          const previous = await headUpstream(bucket, objectKey);
          const pending = store.pendingBytes(bucket.id);
          const breach = quotaBreach(bucket, {
            bytes: bucket.bytes + pending - (previous.exists ? previous.size : 0) + size,
            objects: bucket.objects + (previous.exists ? 0 : 1),
          });
          if (breach) {
            sendError(res, 403, 'QuotaExceeded', breach);
            return;
          }
          const answer = await forward(req, res, {
            method,
            path: objectPathRaw,
            query: rawQuery,
            headers,
            payloadHash,
            stream: true,
          });
          if (answer.status >= 200 && answer.status < 300) {
            store.addUsage(bucket.id, {
              bytes: size - (previous.exists ? previous.size : 0),
              objects: previous.exists ? 0 : 1,
            });
          }
        });
        return;
      }

      if (method === 'DELETE' && !queryHas(rawQuery, 'uploadId')) {
        await store.withBucketLock(bucket.id, async () => {
          const previous = await headUpstream(bucket, objectKey);
          const answer = await forward(req, res, {
            method,
            path: objectPathRaw,
            query: rawQuery,
            headers,
            payloadHash,
          });
          if (answer.status >= 200 && answer.status < 300 && previous.exists) {
            store.addUsage(bucket.id, { bytes: -previous.size, objects: -1 });
          }
        });
        return;
      }

      if (method === 'PUT' && queryHas(rawQuery, 'uploadId')) {
        // UploadPart / UploadPartCopy: the part reserves bucket quota until the
        // upload is completed or aborted.
        const uploadId = queryValue(rawQuery, 'uploadId');
        const partNumber = Number(queryValue(rawQuery, 'partNumber'));
        if (!uploadId || !Number.isInteger(partNumber) || partNumber <= 0) {
          sendError(res, 400, 'InvalidArgument', 'a part upload needs an uploadId and a partNumber');
          return;
        }
        const copySource = req.headers['x-amz-copy-source'];
        let size;
        let rewrittenPath = null;
        if (copySource) {
          const rewritten = resolveCopySource(key, copySource);
          if (rewritten.error) {
            sendError(res, rewritten.error.status, rewritten.error.code, rewritten.error.message);
            return;
          }
          rewrittenPath = rewritten.path;
          const sourceHead = await upstream.bufferedRequest({
            method: 'HEAD',
            path: rewrittenPath,
            payloadHash: sha256Hex(''),
          });
          if (sourceHead.status === 404) {
            sendError(res, 404, 'NoSuchKey', 'the copy source does not exist');
            return;
          }
          if (sourceHead.status !== 200) {
            sendError(res, 502, 'InternalError', `the object store answered ${sourceHead.status} reading the copy source`);
            return;
          }
          size = Number(sourceHead.headers['content-length'] || 0);
        } else {
          const declared = req.headers['content-length'];
          if (declared === undefined) {
            sendError(res, 411, 'MissingContentLength', 'a part upload must carry Content-Length');
            return;
          }
          size = Number(declared);
          if (!Number.isInteger(size) || size < 0) {
            sendError(res, 400, 'InvalidArgument', 'Content-Length is malformed');
            return;
          }
        }
        await store.withBucketLock(bucket.id, async () => {
          const pending = store.pendingBytes(bucket.id);
          const oldPart = store.uploadPartSize(bucket.id, uploadId, partNumber);
          const hadUpload = Boolean(store.uploadsOf(bucket.id)[uploadId]);
          const breach = quotaBreach(bucket, {
            bytes: bucket.bytes + pending - oldPart + size,
            objects: bucket.objects,
          });
          if (breach) {
            sendError(res, 403, 'QuotaExceeded', breach);
            return;
          }
          // Write-ahead: reserve the part before the backend sees it, so a
          // crash after upstream success still counts it; startup reconciliation
          // refreshes the tracked parts from the backend.
          store.recordUploadPart(bucket.id, uploadId, partNumber, size, objectKey);
          const rollback = () => {
            if (oldPart > 0) store.recordUploadPart(bucket.id, uploadId, partNumber, oldPart, objectKey);
            else store.removeUploadPart(bucket.id, uploadId, partNumber, { dropEmpty: !hadUpload });
          };
          let answer;
          try {
            answer = await forward(req, res, {
              method,
              path: objectPathRaw,
              query: rawQuery,
              headers: copySource ? { ...headers, 'x-amz-copy-source': rewrittenPath } : headers,
              payloadHash,
              ...(copySource ? {} : { stream: true }),
            });
          } catch (error) {
            // A transport failure is ambiguous: the backend may have stored the
            // part before the response was lost. Keep the reservation and only
            // release it when the backend's own listing lacks it.
            try {
              const parts = await upstream.listParts(bucket, objectKey, uploadId);
              if (parts === null) rollback();
              else if (parts.size === 0 && !hadUpload) {
                store.removeUploadPart(bucket.id, uploadId, partNumber, { dropEmpty: true });
              } else store.replaceUploadParts(bucket.id, uploadId, parts);
            } catch (_) {
              // still unreachable: the reservation stands and startup
              // reconciliation refreshes it from the backend
            }
            throw error;
          }
          if (answer.status < 200 || answer.status >= 300) rollback();
          else if (copySource) {
            // Reconcile the part's size with the backend: the source can have
            // changed between the HEAD and the copy.
            try {
              const parts = await upstream.listParts(bucket, objectKey, uploadId);
              if (parts === null) rollback();
              else store.replaceUploadParts(bucket.id, uploadId, parts);
            } catch (_) {
              // keep the reservation; startup reconciliation refreshes it
            }
          }
        });
        return;
      }

      if (method === 'DELETE' && queryHas(rawQuery, 'uploadId')) {
        const uploadId = queryValue(rawQuery, 'uploadId');
        await store.withBucketLock(bucket.id, async () => {
          const answer = await forward(req, res, {
            method,
            path: objectPathRaw,
            query: rawQuery,
            headers,
            payloadHash,
          });
          if (answer.status >= 200 && answer.status < 300) store.clearUpload(bucket.id, uploadId);
        });
        return;
      }

      // Only the multipart initiate stays open to POST; any other POST (object
      // upload by form, for one) would write bytes outside quota accounting.
      if (method === 'POST' && !queryHas(rawQuery, 'uploads')) {
        sendError(res, 501, 'NotImplemented', 'that POST operation is not supported');
        return;
      }
      const stream = method === 'PUT' || method === 'POST';
      await forward(req, res, {
        method,
        path: objectPathRaw,
        query: rawQuery,
        headers,
        payloadHash,
        stream,
      });
    } catch (error) {
      if (error.status) {
        sendError(res, error.status === 413 ? 413 : error.status, 'InternalError', error.message);
        return;
      }
      console.error(`[s3-gateway] ${method} ${rawPath} failed: ${error.message}`);
      sendError(res, 502, 'InternalError', 'the object store refused');
    }
  }

  return (req, res) => {
    handle(req, res).catch((error) => {
      console.error(`[s3-gateway] request failed: ${error.message}`);
      sendError(res, 500, 'InternalError', 'the gateway failed');
    });
  };
}


module.exports = { createS3Handler };
