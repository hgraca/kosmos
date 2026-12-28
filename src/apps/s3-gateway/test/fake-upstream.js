// A small S3-compatible (and, when `garage` is on, Garage admin-v2) upstream
// used by the gateway tests. It records what the gateway sent, verifies the
// upstream SigV4 signature, and can enforce Garage's per-key bucket grants.
const http = require('node:http');
const crypto = require('node:crypto');
const { canonicalQuery, parseAuthorization, verifySignature } = require('../sigv4');

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on('data', (chunk) => chunks.push(chunk));
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function decodePart(part) {
  try {
    return decodeURIComponent(part);
  } catch {
    return part;
  }
}

function xmlError(res, status, code) {
  const body = `<?xml version="1.0" encoding="UTF-8"?><Error><Code>${code}</Code><Message>${code}</Message></Error>`;
  res.writeHead(status, { 'content-type': 'application/xml' });
  res.end(body);
}

class FakeUpstream {
  constructor({ garage = false, secrets = {} } = {}) {
    this.garage = garage;
    this.secrets = new Map(Object.entries(secrets));
    this.garageAdminToken = 'garage-admin-token';
    this.buckets = new Map();
    this.uploads = new Map();
    this.adminKeys = new Map();
    this.adminBuckets = new Map();
    this.requests = [];
    this.failCreateKey = false;
    this.failDeleteKeys = new Set();
    this.failUploadPart = false;
    this.dropUploadPartResponse = false;
    this.copySourceGrowth = 0;
    this.nextId = 1;
    this.server = http.createServer((req, res) => {
      this.handle(req, res).catch((error) => {
        console.error('fake upstream error', error);
        res.writeHead(500);
        res.end('error');
      });
    });
  }

  async listen() {
    await new Promise((resolve) => this.server.listen(0, '127.0.0.1', resolve));
    this.port = this.server.address().port;
    this.url = `http://127.0.0.1:${this.port}`;
    return this.url;
  }

  async close() {
    await new Promise((resolve) => this.server.close(resolve));
  }

  async handle(req, res) {
    this.requests.push({ method: req.method, url: req.url, headers: req.headers });
    if (req.url.startsWith('/v2/')) return this.handleAdmin(req, res);
    return this.handleS3(req, res);
  }

  async handleAdmin(req, res) {
    const auth = req.headers.authorization || '';
    if (auth !== `Bearer ${this.garageAdminToken}`) {
      res.writeHead(401, { 'content-type': 'text/plain' });
      res.end('unauthorized');
      return;
    }
    const url = new URL(req.url, 'http://x');
    const endpoint = url.pathname.slice('/v2/'.length);
    const body = (await readBody(req)).toString('utf8');
    const mutations = new Set(['CreateKey', 'CreateBucket', 'DeleteBucket', 'AllowBucketKey']);
    if (mutations.has(endpoint) && req.method !== 'POST') {
      res.writeHead(404, { 'content-type': 'text/plain' });
      res.end('endpoint not found');
      return;
    }
    const params = Object.fromEntries(url.searchParams.entries());
    if (body.trim()) Object.assign(params, JSON.parse(body));
    const json = (value, status = 200) => {
      const text = JSON.stringify(value);
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(text);
    };
    const text = (value, status = 400) => {
      res.writeHead(status, { 'content-type': 'text/plain' });
      res.end(value);
    };
    if (endpoint === 'ListKeysInfo') {
      return json(
        [...this.adminKeys.values()].map((key) => ({
          accessKeyId: key.accessKeyId,
          name: key.name,
          buckets: [...key.grants.entries()].map(([bucketId, permissions]) => ({ id: bucketId, permissions })),
        })),
      );
    }
    if (endpoint === 'CreateKey') {
      if (this.failCreateKey) return text('backend unavailable', 500);
      const id = `GKUP${String(this.nextId++).padStart(12, '0')}`;
      const secret = crypto.randomBytes(24).toString('base64url');
      const key = { accessKeyId: id, secretAccessKey: secret, name: params.name, grants: new Map() };
      this.adminKeys.set(id, key);
      this.secrets.set(id, secret);
      return json({ accessKeyId: id, secretAccessKey: secret, name: params.name });
    }
    if (endpoint === 'GetKeyInfo') {
      const key = this.adminKeys.get(params.id);
      if (!key) return text('no such key', 404);
      return json({
        accessKeyId: key.accessKeyId,
        name: key.name,
        ...(params.showSecretKey === true || params.showSecretKey === 'true'
          ? { secretAccessKey: key.secretAccessKey }
          : {}),
      });
    }
    if (endpoint === 'CreateBucket') {
      if (this.adminBuckets.has(params.globalAlias)) return text('Bucket already exists', 400);
      const id = `b${this.nextId++}`;
      const bucket = { id, name: params.globalAlias, grants: new Map(), objects: new Map() };
      this.adminBuckets.set(params.globalAlias, bucket);
      this.buckets.set(params.globalAlias, bucket);
      return json({ id });
    }
    if (endpoint === 'DeleteBucket') {
      const bucket = [...this.adminBuckets.values()].find((each) => each.id === params.id);
      if (!bucket) return text('not found', 404);
      if (bucket.objects.size > 0) return text('Bucket not empty', 400);
      this.adminBuckets.delete(bucket.name);
      this.buckets.delete(bucket.name);
      res.writeHead(204);
      res.end();
      return;
    }
    if (endpoint === 'AllowBucketKey') {
      const bucket = [...this.adminBuckets.values()].find((each) => each.id === params.bucketId);
      const key = this.adminKeys.get(params.accessKeyId);
      if (!bucket || !key) return text('unknown bucket or key', 404);
      const permissions = { read: Boolean(params.permissions && params.permissions.read), write: Boolean(params.permissions && params.permissions.write) };
      bucket.grants.set(key.accessKeyId, permissions);
      key.grants.set(bucket.id, permissions);
      return json({});
    }
    return text('unknown endpoint', 404);
  }

  verify(req) {
    const raw = req.url;
    const mark = raw.indexOf('?');
    const rawPath = mark === -1 ? raw : raw.slice(0, mark);
    const rawQuery = mark === -1 ? '' : raw.slice(mark + 1);
    const parsed = parseAuthorization(req.headers.authorization);
    if (!parsed) return null;
    const secret = this.secrets.get(parsed.accessKeyId);
    if (!secret) return null;
    for (const name of Object.keys(req.headers)) {
      if (!name.startsWith('x-amz-') || name === 'x-amz-content-sha256') continue;
      if (!parsed.signedHeaderNames.includes(name)) return null;
    }
    const payloadHash = req.headers['x-amz-content-sha256'] || crypto.createHash('sha256').update('').digest('hex');
    const valid = verifySignature({
      method: req.method,
      path: rawPath,
      query: canonicalQuery(rawQuery),
      headers: req.headers,
      parsed,
      payloadHash,
      secretAccessKey: secret,
    });
    if (!valid) return null;
    return { accessKeyId: parsed.accessKeyId };
  }

  async handleS3(req, res) {
    const auth = this.verify(req);
    if (!auth) return xmlError(res, 403, 'SignatureDoesNotMatch');
    const raw = req.url;
    const mark = raw.indexOf('?');
    const rawPath = mark === -1 ? raw : raw.slice(0, mark);
    const rawQuery = mark === -1 ? '' : raw.slice(mark + 1);
    const query = new URLSearchParams(rawQuery);
    const parts = rawPath.split('/').slice(1);
    const bucketName = decodePart(parts[0] || '');
    const key = parts.slice(1).map(decodePart).join('/');
    const method = req.method;
    if (!key && method === 'PUT') {
      if (this.buckets.has(bucketName)) return xmlError(res, 409, 'BucketAlreadyExists');
      this.buckets.set(bucketName, { id: bucketName, name: bucketName, grants: new Map(), objects: new Map() });
      res.writeHead(200);
      res.end();
      return;
    }
    const bucket = this.buckets.get(bucketName);
    if (!bucket) return xmlError(res, 404, 'NoSuchBucket');
    if (this.garage) {
      const grant = bucket.grants.get(auth.accessKeyId);
      if (!grant) return xmlError(res, 403, 'AccessDenied');
      const writes = ['PUT', 'POST', 'DELETE'].includes(req.method);
      if (writes && !grant.write) return xmlError(res, 403, 'AccessDenied');
      if (!writes && !grant.read) return xmlError(res, 403, 'AccessDenied');
    }
    const body = await readBody(req);
    if (!key) {
      if (method === 'GET') {
        const rows = [...bucket.objects.keys()]
          .map((name) => `<Contents><Key>${name}</Key><Size>${bucket.objects.get(name).length}</Size></Contents>`)
          .join('');
        res.writeHead(200, { 'content-type': 'application/xml' });
        res.end(`<ListBucketResult><Name>${bucketName}</Name>${rows}</ListBucketResult>`);
        return;
      }
      if (method === 'HEAD') {
        res.writeHead(200);
        res.end();
        return;
      }
      if (method === 'DELETE') {
        if (bucket.objects.size > 0) return xmlError(res, 409, 'BucketNotEmpty');
        this.buckets.delete(bucketName);
        res.writeHead(204);
        res.end();
        return;
      }
    }
    if (method === 'PUT' && req.headers['x-amz-copy-source'] && !query.has('uploadId')) {
      const source = decodeURIComponent(String(req.headers['x-amz-copy-source'])).replace(/^\//, '');
      const slash = source.indexOf('/');
      const sourceBucket = this.buckets.get(source.slice(0, slash));
      const sourceKey = source.slice(slash + 1);
      const object = sourceBucket && sourceBucket.objects.get(sourceKey);
      if (!object) return xmlError(res, 404, 'NoSuchKey');
      bucket.objects.set(key, Buffer.concat([Buffer.from(object), Buffer.alloc(this.copySourceGrowth, 'g')]));
      res.writeHead(200, { 'content-type': 'application/xml' });
      res.end('<CopyObjectResult/>');
      return;
    }
    if (method === 'PUT' && query.has('uploadId') && req.headers['x-amz-copy-source']) {
      const uploadId = query.get('uploadId');
      const partNumber = Number(query.get('partNumber'));
      const source = decodeURIComponent(String(req.headers['x-amz-copy-source'])).replace(/^\//, '');
      const slash = source.indexOf('/');
      const sourceBucket = this.buckets.get(source.slice(0, slash));
      const sourceKey = source.slice(slash + 1);
      const object = sourceBucket && sourceBucket.objects.get(sourceKey);
      if (!object) return xmlError(res, 404, 'NoSuchKey');
      const id = `${bucketName}/${key}/${uploadId}`;
      if (!this.uploads.has(id)) this.uploads.set(id, new Map());
      this.uploads
        .get(id)
        .set(partNumber, Buffer.concat([Buffer.from(object), Buffer.alloc(this.copySourceGrowth, 'g')]));
      res.writeHead(200, { 'content-type': 'application/xml' });
      res.end('<CopyPartResult/>');
      return;
    }
    if (method === 'PUT' && query.has('uploadId')) {
      if (this.failUploadPart) return xmlError(res, 500, 'InternalError');
      const uploadId = query.get('uploadId');
      const partNumber = Number(query.get('partNumber'));
      const id = `${bucketName}/${key}/${uploadId}`;
      if (!this.uploads.has(id)) this.uploads.set(id, new Map());
      this.uploads.get(id).set(partNumber, body);
      if (this.dropUploadPartResponse) {
        req.socket.destroy();
        return;
      }
      res.writeHead(200, { etag: `"part${partNumber}"` });
      res.end();
      return;
    }
    if (method === 'POST' && query.has('uploads')) {
      const uploadId = `u${this.nextId++}`;
      this.uploads.set(`${bucketName}/${key}/${uploadId}`, new Map());
      res.writeHead(200, { 'content-type': 'application/xml' });
      res.end(`<InitiateMultipartUploadResult><UploadId>${uploadId}</UploadId></InitiateMultipartUploadResult>`);
      return;
    }
    if (method === 'GET' && query.has('uploadId')) {
      const id = `${bucketName}/${key}/${query.get('uploadId')}`;
      const parts = this.uploads.get(id);
      if (!parts) return xmlError(res, 404, 'NoSuchUpload');
      const rows = [...parts.entries()]
        .map(([number, data]) => `<Part><PartNumber>${number}</PartNumber><Size>${data.length}</Size></Part>`)
        .join('');
      res.writeHead(200, { 'content-type': 'application/xml' });
      res.end(`<ListPartsResult>${rows}</ListPartsResult>`);
      return;
    }
    if (method === 'POST' && query.has('uploadId')) {
      const id = `${bucketName}/${key}/${query.get('uploadId')}`;
      const parts = this.uploads.get(id);
      if (!parts) return xmlError(res, 404, 'NoSuchUpload');
      const wanted = [...body.toString('utf8').matchAll(/<PartNumber>(\d+)<\/PartNumber>/g)].map((m) => Number(m[1]));
      const data = Buffer.concat(wanted.map((number) => parts.get(number) || Buffer.alloc(0)));
      bucket.objects.set(key, data);
      this.uploads.delete(id);
      res.writeHead(200, { 'content-type': 'application/xml' });
      res.end('<CompleteMultipartUploadResult/>');
      return;
    }
    if (method === 'DELETE' && query.has('uploadId')) {
      this.uploads.delete(`${bucketName}/${key}/${query.get('uploadId')}`);
      res.writeHead(204);
      res.end();
      return;
    }
    if (method === 'POST' && query.has('delete')) {
      const keys = [...body.toString('utf8').matchAll(/<Key>([\s\S]*?)<\/Key>/g)].map((m) => m[1]);
      const encodeKey = (value) => (query.get('encoding-type') === 'url' ? encodeURIComponent(value) : value);
      const rows = [];
      for (const each of keys) {
        if (this.failDeleteKeys.has(each)) {
          rows.push(`<Error><Key>${encodeKey(each)}</Key><Code>AccessDenied</Code></Error>`);
          continue;
        }
        bucket.objects.delete(each);
        rows.push(`<Deleted><Key>${encodeKey(each)}</Key></Deleted>`);
      }
      res.writeHead(200, { 'content-type': 'application/xml' });
      res.end(`<DeleteResult>${rows.join('')}</DeleteResult>`);
      return;
    }
    if (method === 'HEAD') {
      const object = bucket.objects.get(key);
      if (!object) return xmlError(res, 404, 'NoSuchKey');
      res.writeHead(200, { 'content-length': String(object.length), etag: '"fake"' });
      res.end();
      return;
    }
    if (method === 'GET') {
      const object = bucket.objects.get(key);
      if (!object) return xmlError(res, 404, 'NoSuchKey');
      res.writeHead(200, { 'content-length': String(object.length) });
      res.end(object);
      return;
    }
    if (method === 'PUT') {
      bucket.objects.set(key, body);
      res.writeHead(200, { etag: '"fake"' });
      res.end();
      return;
    }
    if (method === 'DELETE') {
      bucket.objects.delete(key);
      res.writeHead(204);
      res.end();
      return;
    }
    res.writeHead(400);
    res.end();
  }
}

module.exports = { FakeUpstream };
