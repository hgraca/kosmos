// The gateway's durable state: member buckets, minted credentials, their grants
// and local aliases, the quota policy and the usage counters used to enforce
// it. One JSON document on the state volume, replaced atomically on each change.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

class HttpError extends Error {
  constructor(status, message, detail = '') {
    super(message);
    this.status = status;
    this.detail = detail;
  }
}

// One operation at a time, in arrival order.
function createSerializer() {
  let tail = Promise.resolve();
  return (run) => {
    const next = tail.then(run, run);
    tail = next.then(
      () => {},
      () => {},
    );
    return next;
  };
}

function emptyState() {
  return { version: 1, buckets: {}, keys: {}, uploads: {} };
}

function validBucketName(name) {
  return typeof name === 'string' && name.length >= 3 && name.length <= 63 && /^[a-z0-9][a-z0-9-]*[a-z0-9]$/.test(name);
}

function validAlias(value) {
  const alias = String(value || '');
  return alias.length > 0 && alias.length <= 63 && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(alias);
}

function validQuotas(quotas) {
  if (!quotas || typeof quotas !== 'object') throw new HttpError(400, 'quotas must be an object');
  const maxSize = Number(quotas.maxSize);
  if (!Number.isInteger(maxSize) || maxSize <= 0) {
    throw new HttpError(400, 'quotas.maxSize must be a positive integer');
  }
  const rawObjects = quotas.maxObjects;
  const maxObjects = rawObjects === null || rawObjects === undefined ? null : Number(rawObjects);
  if (maxObjects !== null && (!Number.isInteger(maxObjects) || maxObjects <= 0)) {
    throw new HttpError(400, 'quotas.maxObjects must be a positive integer or null');
  }
  return { maxSize, maxObjects };
}

function parseExpiration(value) {
  if (value === undefined || value === null || value === '') return null;
  const when = Date.parse(String(value));
  if (!Number.isFinite(when)) throw new HttpError(400, 'expiration must be an ISO timestamp');
  return new Date(when).toISOString();
}

// The quota policy's default, read once at boot; the gateway refuses to start
// without it rather than serving buckets with no limit.
function readDefaultQuotas(file) {
  if (!file) throw new Error('the bucket quota policy path is not configured');
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (error) {
    throw new Error(`cannot read ${file}: ${error.message}`);
  }
  let parsed;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new Error(`${file} is not valid JSON`);
  }
  const chosen = parsed && parsed.default;
  if (!chosen) throw new Error(`${file}: default quota is missing`);
  return validQuotas({ maxSize: chosen.maxSize, maxObjects: chosen.maxObjects });
}

class Store {
  constructor({ file = '', quotasFile = '' } = {}) {
    this.file = file;
    this.state = this.load();
    this.defaultQuotas = readDefaultQuotas(quotasFile);
    for (const bucket of Object.values(this.state.buckets)) {
      if (!bucket.quotas) bucket.quotas = this.defaultQuotas;
    }
    this.adminLock = createSerializer();
    this.bucketLocks = new Map();
  }

  load() {
    if (!this.file) return emptyState();
    let text;
    try {
      text = fs.readFileSync(this.file, 'utf8');
    } catch (error) {
      if (error.code === 'ENOENT') return emptyState();
      throw new Error(`cannot read ${this.file}: ${error.message}`);
    }
    let parsed;
    try {
      parsed = JSON.parse(text);
    } catch {
      throw new Error(`${this.file} is not valid JSON`);
    }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed) || !parsed.buckets || !parsed.keys) {
      throw new Error(`${this.file} is malformed`);
    }
    for (const bucket of Object.values(parsed.buckets)) {
      bucket.bytes = Number(bucket.bytes) || 0;
      bucket.objects = Number(bucket.objects) || 0;
      bucket.quotas = bucket.quotas || null;
    }
    for (const key of Object.values(parsed.keys)) {
      key.grants = key.grants || {};
      key.aliases = key.aliases || {};
    }
    parsed.uploads = parsed.uploads && typeof parsed.uploads === 'object' ? parsed.uploads : {};
    for (const bucketId of Object.keys(parsed.uploads)) {
      if (!parsed.buckets[bucketId]) delete parsed.uploads[bucketId];
    }
    return parsed;
  }

  persist() {
    if (!this.file) return;
    fs.mkdirSync(path.dirname(this.file), { recursive: true });
    const temp = `${this.file}.${process.pid}.tmp`;
    fs.writeFileSync(temp, JSON.stringify(this.state), { mode: 0o600 });
    fs.renameSync(temp, this.file);
  }

  withBucketLock(bucketId, run) {
    if (!this.bucketLocks.has(bucketId)) this.bucketLocks.set(bucketId, createSerializer());
    return this.bucketLocks.get(bucketId)(run);
  }

  listBuckets() {
    return Object.values(this.state.buckets).sort((a, b) => a.name.localeCompare(b.name));
  }

  bucketsNamed(name) {
    return this.listBuckets().filter((bucket) => bucket.name === name);
  }

  bucketByName(name) {
    return this.bucketsNamed(name)[0] || null;
  }

  bucketById(id) {
    return this.state.buckets[String(id || '')] || null;
  }

  listKeys() {
    return Object.values(this.state.keys).sort((a, b) => a.accessKeyId.localeCompare(b.accessKeyId));
  }

  keysNamed(name) {
    return this.listKeys().filter((key) => key.name === name);
  }

  keyById(id) {
    return this.state.keys[String(id || '')] || null;
  }

  createBucket({ name, quotas = null, upstreamId = null }) {
    if (!validBucketName(name)) throw new HttpError(400, 'invalid bucket name');
    if (this.bucketByName(name)) throw new HttpError(400, `Bucket already exists: ${name}`);
    let id = crypto.randomBytes(8).toString('hex');
    while (this.state.buckets[id]) id = crypto.randomBytes(8).toString('hex');
    const bucket = {
      id,
      name,
      createdAt: new Date().toISOString(),
      quotas: quotas ? validQuotas(quotas) : this.defaultQuotas,
      bytes: 0,
      objects: 0,
    };
    if (upstreamId) bucket.upstreamId = upstreamId;
    this.state.buckets[id] = bucket;
    this.persist();
    return bucket;
  }

  deleteBucket(id) {
    const bucket = this.bucketById(id);
    if (!bucket) throw new HttpError(404, 'no such bucket');
    delete this.state.buckets[bucket.id];
    delete this.state.uploads[bucket.id];
    for (const key of Object.values(this.state.keys)) {
      delete key.grants[bucket.id];
      delete key.aliases[bucket.id];
    }
    this.persist();
  }

  updateQuotas(bucketId, quotas) {
    const bucket = this.bucketById(bucketId);
    if (!bucket) throw new HttpError(404, 'no such bucket');
    bucket.quotas = validQuotas(quotas);
    this.persist();
    return bucket;
  }

  createKey({ name, expiration = null, neverExpires = false }) {
    const keyName = String(name || '');
    if (!keyName || keyName.length > 256) throw new HttpError(400, 'a key name is required');
    const expires = neverExpires ? null : parseExpiration(expiration);
    let accessKeyId = `GK${crypto.randomBytes(8).toString('hex').toUpperCase()}`;
    while (this.state.keys[accessKeyId]) accessKeyId = `GK${crypto.randomBytes(8).toString('hex').toUpperCase()}`;
    const key = {
      accessKeyId,
      secretAccessKey: crypto.randomBytes(30).toString('base64url'),
      name: keyName,
      expiration: expires,
      createdAt: new Date().toISOString(),
      grants: {},
      aliases: {},
    };
    this.state.keys[accessKeyId] = key;
    this.persist();
    return key;
  }

  deleteKey(accessKeyId) {
    const key = this.keyById(accessKeyId);
    if (!key) throw new HttpError(404, 'no such key');
    delete this.state.keys[key.accessKeyId];
    this.persist();
  }

  setGrant(bucketId, accessKeyId, permissions) {
    const bucket = this.bucketById(bucketId);
    if (!bucket) throw new HttpError(404, 'no such bucket');
    const key = this.keyById(accessKeyId);
    if (!key) throw new HttpError(404, 'no such key');
    key.grants[bucket.id] = {
      read: Boolean(permissions && permissions.read),
      write: Boolean(permissions && permissions.write),
    };
    this.persist();
    return key.grants[bucket.id];
  }

  setAlias(bucketId, accessKeyId, localAlias) {
    const bucket = this.bucketById(bucketId);
    if (!bucket) throw new HttpError(404, 'no such bucket');
    const key = this.keyById(accessKeyId);
    if (!key) throw new HttpError(404, 'no such key');
    if (!validAlias(localAlias)) throw new HttpError(400, 'invalid local alias');
    for (const [otherBucket, alias] of Object.entries(key.aliases)) {
      if (otherBucket !== bucket.id && alias === localAlias) {
        throw new HttpError(400, `alias ${localAlias} is already used on another bucket`);
      }
    }
    key.aliases[bucket.id] = String(localAlias);
    this.persist();
  }

  replaceUsage(bucketId, { bytes = 0, objects = 0 }) {
    const bucket = this.bucketById(bucketId);
    if (!bucket) return;
    bucket.bytes = Math.max(0, Number(bytes) || 0);
    bucket.objects = Math.max(0, Number(objects) || 0);
  }

  uploadsOf(bucketId) {
    return this.state.uploads[bucketId] || {};
  }

  pendingBytes(bucketId) {
    let total = 0;
    for (const upload of Object.values(this.uploadsOf(bucketId))) {
      for (const size of Object.values(upload.parts || {})) total += Number(size) || 0;
    }
    return total;
  }

  uploadBytes(bucketId, uploadId) {
    const upload = this.uploadsOf(bucketId)[uploadId];
    if (!upload) return 0;
    let total = 0;
    for (const size of Object.values(upload.parts || {})) total += Number(size) || 0;
    return total;
  }

  uploadPartSize(bucketId, uploadId, partNumber) {
    const upload = this.uploadsOf(bucketId)[uploadId];
    if (!upload) return 0;
    return Number((upload.parts || {})[partNumber]) || 0;
  }

  recordUploadPart(bucketId, uploadId, partNumber, size, key = '') {
    const bucket = this.bucketById(bucketId);
    if (!bucket) return;
    if (!this.state.uploads[bucketId]) this.state.uploads[bucketId] = {};
    const upload = this.state.uploads[bucketId][uploadId] || { key: '', parts: {} };
    if (key) upload.key = key;
    upload.parts[String(partNumber)] = Number(size) || 0;
    this.state.uploads[bucketId][uploadId] = upload;
    this.persist();
  }

  removeUploadPart(bucketId, uploadId, partNumber, { dropEmpty = false, persist = true } = {}) {
    const bucketUploads = this.state.uploads[bucketId];
    const upload = bucketUploads && bucketUploads[uploadId];
    if (!upload) return;
    delete upload.parts[String(partNumber)];
    if (dropEmpty && Object.keys(upload.parts).length === 0) {
      delete bucketUploads[uploadId];
      if (Object.keys(bucketUploads).length === 0) delete this.state.uploads[bucketId];
    }
    if (persist) this.persist();
  }

  replaceUploadParts(bucketId, uploadId, parts, { persist = true } = {}) {
    const upload = this.uploadsOf(bucketId)[uploadId];
    if (!upload) return;
    const next = {};
    for (const [number, size] of parts) next[String(number)] = Number(size) || 0;
    upload.parts = next;
    if (persist) this.persist();
  }

  clearUpload(bucketId, uploadId, { persist = true } = {}) {
    const bucketUploads = this.state.uploads[bucketId];
    if (!bucketUploads || !bucketUploads[uploadId]) return;
    delete bucketUploads[uploadId];
    if (Object.keys(bucketUploads).length === 0) delete this.state.uploads[bucketId];
    if (persist) this.persist();
  }

  addUsage(bucketId, { bytes = 0, objects = 0 }) {
    const bucket = this.bucketById(bucketId);
    if (!bucket) return;
    bucket.bytes = Math.max(0, bucket.bytes + bytes);
    bucket.objects = Math.max(0, bucket.objects + objects);
    this.persist();
  }

  grantsOf(key) {
    return Object.entries(key.grants || {})
      .filter(([bucketId]) => this.state.buckets[bucketId])
      .map(([bucketId, permissions]) => ({
        id: bucketId,
        permissions: { read: Boolean(permissions.read), write: Boolean(permissions.write) },
        localAliases: key.aliases && key.aliases[bucketId] ? [key.aliases[bucketId]] : [],
      }));
  }
}

module.exports = {
  Store,
  HttpError,
  createSerializer,
  validBucketName,
  validAlias,
  validQuotas,
  parseExpiration,
  readDefaultQuotas,
};
