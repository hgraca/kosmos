// Creates the buckets and credentials one member owns, and nothing else.
//
// The portal asks on the session's behalf and holds the bearer token between
// them. This service holds the one credential that can administer the S3
// gateway's member buckets, and it is the only place a member's S3 key is
// minted. It serves nothing public and knows no session of its own.
const http = require('node:http');
const fs = require('node:fs');
const crypto = require('node:crypto');
const { capabilityValid } = require('./import');
const { createS3Client, signV4, objectPath } = require('./s3');

const PORT = Number(process.env.PORT || 8091);
const ADMIN_URL = process.env.STORAGE_ADMIN_URL || '';
const ADMIN_TOKEN = process.env.STORAGE_ADMIN_TOKEN || '';
const TOKEN = process.env.STORAGE_TOKEN || '';
// A narrower bearer for the cloud importer: it may read bucket usage and mint
// and remove only its own temporary import credentials, never touch buckets or
// member credentials.
const IMPORT_TOKEN = process.env.IMPORT_TOKEN || '';
// Only the portal signs a request's capability; the storage service verifies it
// against the account's namespace and request id before minting or deleting an
// import key.
const IMPORT_CAPABILITY_KEY = process.env.IMPORT_CAPABILITY_KEY || '';
// The state volume that keeps capability revocations across restarts.
const STATE_DIR = process.env.STATE_DIR || '';
const REVOKED_FILE = STATE_DIR ? `${STATE_DIR}/revoked-capabilities.json` : '';
// A capability lives at most the request TTL (7 days); a revocation is kept a
// day longer and then pruned.
const REVOCATION_RETENTION_MS = 8 * 24 * 60 * 60 * 1000;
const QUOTAS_FILE = process.env.QUOTAS_FILE || '/etc/talos-cloud/bucket-quotas.json';
// The S3 data path for the platform's own feedback screenshots. The bucket and
// its single key are created here through the administration API; the objects
// travel over this address, signed with that key.
const S3_URL = process.env.STORAGE_S3_URL || '';
const FEEDBACK_BUCKET = 'feedback-attachments';
const FEEDBACK_KEY = 'sites-feedback';
// The bucket's ownership record: a key never handed out, granted read alone,
// and required on any bucket this service adopts.
const FEEDBACK_MARKER = 'owner-feedback-attachments';
const MAX_OBJECT_BYTES = 5 * 1024 * 1024;
const OBJECT_KEY = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|webp)$/;

if (!ADMIN_TOKEN) throw new Error('STORAGE_ADMIN_TOKEN must be set');
if (!TOKEN) throw new Error('STORAGE_TOKEN must be set');

let adminURL;
try {
  adminURL = new URL(ADMIN_URL);
} catch {
  throw new Error(`STORAGE_ADMIN_URL is not a URL: ${ADMIN_URL}`);
}
if (!/^https?:$/.test(adminURL.protocol)) {
  throw new Error(`STORAGE_ADMIN_URL must be an http(s) URL: ${ADMIN_URL}`);
}

// A name a member types: one DNS dot-free label, so it survives every S3 client
// and every URL a person may build from it. A double dash is reserved by the
// grammar, so the label boundary stays unambiguous.
const LABEL = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
// The account's namespace is its Keycloak user id: a fixed-length, opaque uuid
// prefix that no other account or environment can collide with.
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

function validNamespace(value) {
  return UUID.test(String(value || ''));
}
// S3's limit: `<uuid>-` is paid for first, so the label gets what is left.
const MAX_NAME = 63;
const MAX_LABEL = MAX_NAME - 36 - 1;
const DEFAULT_LABEL = 'default';
// A credential name is not part of a bucket name, so it keeps the old bound.
const MAX_CREDENTIAL = 40;
const BODY_LIMIT = 8 * 1024;
const PAGE = 500;
const MAX_EXPIRY_DAYS = 3650;
// A quota is per bucket, so without these a member's usage is unbounded however
// small the default is: the ceiling belongs to the account, not to one bucket.
const LIMITS = { buckets: 20, credentials: 8 };

function validLabel(value) {
  const label = String(value || '');
  return label.length <= MAX_LABEL && LABEL.test(label);
}

function validCredentialName(value) {
  const name = String(value || '');
  return name.length <= MAX_CREDENTIAL && LABEL.test(name);
}

// The room the namespace leaves for a label, once `<uuid>-` is paid for.
function labelBudget(namespace) {
  return MAX_NAME - `${namespace}-`.length;
}

function withinLimit(count, limit) {
  return count < limit;
}

// `decodeURIComponent` throws on a malformed escape, and a request path is not a
// trusted string: a throw here would leave the handler before it can answer.
function decode(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    return null;
  }
}

// One in-flight mint per (namespace, bucket, label): Garage accepts two keys with
// one name, and two tabs would then hold two credentials the page cannot tell
// apart. This process is the only replica, so the lock's scope is the whole story.
// Everything that creates or destroys a record for an account holds this lock:
// two creates arriving together would each make the account's marker key, and a
// mint landing during a bucket deletion would leave a credential still holding a
// valid secret on a bucket that no longer exists.
const busy = new Set();

function send(res, status, body) {
  res.writeHead(status, body ? { 'content-type': 'application/json' } : {});
  res.end(body ? JSON.stringify(body) : undefined);
}

// Every name one member owns is led by their uuid. A member's default bucket is
// `<uuid>-default`; the buckets they create are `<uuid>-<label>`.
//
// The fixed-length uuid prefix is the whole safety of the scheme: another
// namespace never shares it, so `<uuid>-<label>` cannot equal any other
// account's bucket whatever the label says.
//
// A name is still not proof of ownership: an operator or an older flow can
// leave a bucket inside this namespace. So every bucket this service creates
// carries a grant for one **marker key** per account, which the member never
// sees and cannot use as an S3 credential. The default bucket the seed makes is
// the one exception, and it is recognised by its name and the seeded key's
// grant because the seed is what creates it.
function defaultBucketName(namespace) {
  return `${namespace}-${DEFAULT_LABEL}`;
}

function bucketName(namespace, label) {
  return `${namespace}-${label || DEFAULT_LABEL}`;
}

function inNamespace(name, namespace) {
  return String(name).startsWith(`${namespace}-`);
}

function labelOf(name, namespace) {
  const own = `${namespace}-`;
  return String(name).startsWith(own) ? name.slice(own.length) : '';
}

function ownerKeyName(namespace) {
  return defaultBucketName(namespace);
}

// The account's ownership record. It is a gateway key only because the record
// needs storage; no secret of it is ever read, stored or handed out.
function markerKeyName(namespace) {
  return `owner-${namespace}`;
}

// A credential is named after the bucket it opens, so one key list carries the
// whole namespace and a key granted by an operator is never mistaken for one.
function credentialPrefix(name) {
  return `${name}.`;
}

function quotaFor(config) {
  const chosen = config && config.default;
  const maxSize = Number(chosen && chosen.maxSize);
  if (!Number.isInteger(maxSize) || maxSize <= 0) {
    throw new Error(`${QUOTAS_FILE}: default.maxSize must be a positive number of bytes`);
  }
  const objects = chosen.maxObjects;
  const maxObjects = objects === null || objects === undefined ? null : Number(objects);
  if (maxObjects !== null && (!Number.isInteger(maxObjects) || maxObjects <= 0)) {
    throw new Error(`${QUOTAS_FILE}: default.maxObjects must be a positive number or null`);
  }
  // Garage takes both or neither; one null with one number is a full statement.
  return { maxSize, maxObjects };
}

function readQuotas() {
  let parsed;
  try {
    parsed = JSON.parse(fs.readFileSync(QUOTAS_FILE, 'utf8'));
  } catch (error) {
    throw new Error(`cannot read the quota policy: ${error.message}`);
  }
  return quotaFor(parsed);
}

async function admin(endpoint, { method = 'GET', query, body } = {}) {
  const url = new URL(`/v2/${endpoint}`, adminURL);
  for (const [key, value] of Object.entries(query || {})) {
    if (value !== undefined && value !== null) url.searchParams.set(key, String(value));
  }
  // Garage takes its query parameters on POST as well: a mutation is a POST with
  // no body, and sending it as a GET answers "unknown endpoint".
  const response = await fetch(url, {
    method,
    headers: {
      authorization: `Bearer ${ADMIN_TOKEN}`,
      ...(body === undefined ? {} : { 'content-type': 'application/json' }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!response.ok) {
    const detail = await response.text().catch(() => '');
    const error = new Error(`${endpoint} answered ${response.status}`);
    error.upstream = response.status;
    error.detail = detail.slice(0, 200);
    throw error;
  }
  return response.status === 204 ? null : response.json().catch(() => null);
}

// Neither list endpoint filters, and a cluster's whole set can outgrow one page,
// so the cursor is followed until the list ends.
async function listAll(endpoint) {
  const items = [];
  let offset = null;
  for (;;) {
    const page = await admin(endpoint, { query: { limit: PAGE, offset: offset || undefined } });
    const rows = Array.isArray(page) ? page : [];
    items.push(...rows);
    if (rows.length < PAGE) return items;
    offset = endpoint === 'ListBuckets' ? rows[rows.length - 1].id : rows[rows.length - 1].accessKeyId;
    if (!offset) return items;
  }
}

// The buckets a member owns, each with its credentials and its usage.
//
// Two records decide ownership, and both are grants rather than names: the key
// the seed made holds `<uuid>-default`, and the account's marker key holds every
// bucket this service created for it. A name that merely looks like theirs
// carries neither grant and is not theirs to touch.
async function memberBuckets(namespace) {
  const [buckets, keys] = await Promise.all([listAll('ListBuckets'), listAll('ListKeysInfo')]);
  // Names are not unique on the gateway, so the seeded key is identified by the
  // one thing that cannot be copied: its grant on the account's default bucket.
  const named = keys.filter((key) => key.name === ownerKeyName(namespace));
  if (named.length === 0) return { owner: null, marker: null, buckets: [] };
  if (named.length > 1) {
    console.error(`[storage] ${namespace} has ${named.length} seeded keys; refusing to guess`);
    return { owner: null, marker: null, buckets: [] };
  }
  // A name is only how the record is found; the grant below is what it proves. A
  // second key with the same name is a name that no longer identifies one record,
  // so the account fails closed rather than picking one of them.
  const markers = keys.filter((key) => key.name === markerKeyName(namespace));
  if (markers.length > 1) {
    console.error(`[storage] ${namespace} has ${markers.length} ownership records; refusing to guess`);
    return { owner: null, marker: null, buckets: [] };
  }

  const ours = buckets.filter((bucket) =>
    bucket.globalAliases.some((alias) => inNamespace(alias, namespace)),
  );
  const infos = await Promise.all(
    ours.map((bucket) => admin('GetBucketInfo', { query: { id: bucket.id } })),
  );

  const defaultName = defaultBucketName(namespace);
  const defaultInfo = infos.find((info) => info.globalAliases.includes(defaultName)) || null;
  const grantedOnDefault = (key) =>
    Boolean(defaultInfo) && defaultInfo.keys.some((each) => each.accessKeyId === key.accessKeyId);
  // The seeded key is the one granted on the default bucket. A name that matches
  // but carries no grant is a copy, so there is no fallback to it: an account
  // without that grant has no storage this service may act on.
  const owner = named.find(grantedOnDefault) || null;
  if (!owner) return { owner: null, marker: markers[0] || null, buckets: [] };

  const expiry = new Map(keys.map((key) => [key.accessKeyId, key.expiration || null]));
  const owned = infos
    .filter((info) => {
      // The seeded default bucket is recognised by its name *and* the seeded key's
      // grant: a bucket left behind by an interrupted seed carries the name alone,
      // and would otherwise be listed as this account's without ever being granted
      // to it. Anything else needs this account's marker grant.
      if (info.globalAliases.includes(defaultName)) {
        return info.keys.some((key) => key.accessKeyId === owner.accessKeyId);
      }
      const marked = markers.map((key) => key.accessKeyId);
      return info.keys.some((key) => marked.includes(key.accessKeyId));
    })
    .map((info) => {
      const name = info.globalAliases.find((alias) => inNamespace(alias, namespace)) || '';
      const prefix = credentialPrefix(name);
      // A credential is a key this service minted, and minting one always sets a
      // bucket-local alias on it. The alias is the second half of that record, so
      // an operator's key that merely copies the name is not listed, revealed or
      // revoked by mistake.
      const alias = labelOf(name, namespace) || DEFAULT_LABEL;
      return {
        label: labelOf(name, namespace),
        name,
        bytes: info.bytes,
        objects: info.objects,
        quota: info.quotas || null,
        credentials: info.keys
          .filter((key) => key.name.startsWith(prefix))
          // Garage v2.5.0 names this `bucketLocalAliases` on a bucket's key list;
          // `localAliases` is the name a later version may use. Accepting both
          // means an upgrade cannot silently hide every credential.
          .filter((key) => (key.bucketLocalAliases || key.localAliases || []).includes(alias))
          .map((key) => ({
            accessKeyId: key.accessKeyId,
            label: key.name.slice(prefix.length),
            read: Boolean(key.permissions && key.permissions.read),
            write: Boolean(key.permissions && key.permissions.write),
            expiration: expiry.get(key.accessKeyId) || null,
          })),
      };
    })
    .sort((left, right) => left.name.localeCompare(right.name));

  // The default bucket leads: it is the one that exists before anything is created.
  owned.sort((left, right) => (left.label === DEFAULT_LABEL ? -1 : right.label === DEFAULT_LABEL ? 1 : 0));
  return { owner, marker: markers[0] || null, buckets: owned };
}

async function bucketFor(namespace, label) {
  const { owner, marker, buckets } = await memberBuckets(namespace);
  if (!owner) {
    const error = new Error('this account has no storage yet');
    error.status = 404;
    throw error;
  }
  const wanted = label ? bucketName(namespace, label) : defaultBucketName(namespace);
  const bucket = buckets.find((each) => each.name === wanted);
  if (!bucket) {
    const error = new Error('no such bucket');
    error.status = 404;
    throw error;
  }
  return { owner, marker, bucket };
}

function expiryFrom(days) {
  if (days === undefined || days === null || days === '') return null;
  const count = Number(days);
  if (!Number.isInteger(count) || count < 1 || count > MAX_EXPIRY_DAYS) {
    const error = new Error(`an expiry is 1 to ${MAX_EXPIRY_DAYS} whole days, or none`);
    error.status = 400;
    throw error;
  }
  const when = new Date(Date.now() + count * 24 * 60 * 60 * 1000);
  return when.toISOString();
}

async function readBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > BODY_LIMIT) {
      const error = new Error('the body is too large');
      error.status = 413;
      throw error;
    }
    chunks.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
  } catch {
    const error = new Error('the body is not json');
    error.status = 400;
    throw error;
  }
}

function fail(res, error) {
  if (error.status) {
    send(res, error.status, { error: error.message });
    return;
  }
  console.error(`[storage] ${error.message}${error.detail ? `: ${error.detail}` : ''}`);
  // Garage's own refusal of a member's request is not an outage, and its detail —
  // bucket ids, key names — is for the log, not for the browser.
  if (error.upstream === 400 && /not empty|already exists/i.test(error.detail || '')) {
    send(res, 409, { error: 'the object store refused that change' });
    return;
  }
  // A rejected credential looks exactly like an outage from here, and it is the
  // failure this system can actually suffer: say so, because the log carries the
  // status that decides it.
  if (error.upstream === 401 || error.upstream === 403) {
    send(res, 503, { error: 'storage is not configured to reach the object store' });
    return;
  }
  send(res, 502, { error: 'the object store refused' });
}

function validObjectKey(value) {
  return typeof value === 'string' && OBJECT_KEY.test(value);
}

let feedbackAccess = null;
let feedbackProvisioning = null;

// The feedback bucket and its key are the platform's own, made once and kept:
// the key's secret is read back through the administration API whenever this
// process needs it, so a restart does not need a secret of its own.
async function provisionFeedback() {
  const quotas = readQuotas();
  const buckets = await listAll('ListBuckets');
  const existing = buckets.find((each) => each.globalAliases.includes(FEEDBACK_BUCKET)) || null;
  const keys = await listAll('ListKeysInfo');
  // Names are not unique in Garage: two keys with one name cannot say which is
  // ours, so the service fails closed rather than choosing one.
  const soleNamed = (name) => {
    const named = keys.filter((each) => each.name === name);
    if (named.length > 1) {
      throw new Error(`${named.length} keys are named ${name}; refusing to choose one`);
    }
    return named[0] || null;
  };
  let key = soleNamed(FEEDBACK_KEY);
  let marker = soleNamed(FEEDBACK_MARKER);

  let bucket = existing;
  const grant = (bucketId, accessKeyId, permissions) =>
    admin('AllowBucketKey', { method: 'POST', body: { bucketId, accessKeyId, permissions } });
  if (bucket) {
    // Never adopt a bucket: only one granted to our key and our ownership record
    // alone is ours, since any other granted key could read screenshots direct.
    const info = await admin('GetBucketInfo', { query: { id: bucket.id } });
    const grants = Array.isArray(info && info.keys) ? info.keys : [];
    const granted = new Set(grants.map((each) => each.accessKeyId));
    if (
      !key ||
      !marker ||
      grants.length !== 2 ||
      !granted.has(key.accessKeyId) ||
      !granted.has(marker.accessKeyId)
    ) {
      throw new Error(
        `${FEEDBACK_BUCKET} exists without its ${FEEDBACK_KEY} and ${FEEDBACK_MARKER} grants; refusing to adopt it`,
      );
    }
    // Re-apply the policy so a bucket left without its quota gets one before use.
    await admin('UpdateBucket', { method: 'POST', query: { id: bucket.id }, body: { quotas } });
    await grant(bucket.id, key.accessKeyId, { read: true, write: true });
    await grant(bucket.id, marker.accessKeyId, { read: true });
  } else {
    if (key || marker) {
      throw new Error(`${FEEDBACK_KEY} or ${FEEDBACK_MARKER} exists without ${FEEDBACK_BUCKET}; refusing to adopt it`);
    }
    let created = null;
    try {
      const createdMarker = await admin('CreateKey', {
        method: 'POST',
        body: { name: FEEDBACK_MARKER, neverExpires: true },
      });
      marker = { accessKeyId: createdMarker.accessKeyId };
      const createdKey = await admin('CreateKey', {
        method: 'POST',
        body: { name: FEEDBACK_KEY, neverExpires: true },
      });
      key = { accessKeyId: createdKey.accessKeyId };
      created = await admin('CreateBucket', { method: 'POST', body: { globalAlias: FEEDBACK_BUCKET } });
      await admin('UpdateBucket', { method: 'POST', query: { id: created.id }, body: { quotas } });
      await grant(created.id, key.accessKeyId, { read: true, write: true });
      await grant(created.id, marker.accessKeyId, { read: true });
    } catch (error) {
      // A half-made set could not be adopted on the next try, so undo it now.
      if (created) {
        await admin('DeleteBucket', { method: 'POST', query: { id: created.id } }).catch(() => {});
      }
      if (key) await admin('DeleteKey', { method: 'POST', query: { id: key.accessKeyId } }).catch(() => {});
      if (marker) await admin('DeleteKey', { method: 'POST', query: { id: marker.accessKeyId } }).catch(() => {});
      throw error;
    }
    bucket = { id: created.id };
    console.log(`[storage] created ${FEEDBACK_BUCKET}`);
  }

  const info = await admin('GetKeyInfo', { query: { id: key.accessKeyId, showSecretKey: true } });
  if (!info || !info.secretAccessKey) {
    throw new Error('the feedback attachment key has no secret to use');
  }
  return { accessKeyId: key.accessKeyId, secretAccessKey: info.secretAccessKey };
}

async function feedbackCredentials() {
  if (feedbackAccess) return feedbackAccess;
  if (!feedbackProvisioning) {
    feedbackProvisioning = provisionFeedback()
      .then((credentials) => {
        feedbackAccess = credentials;
        feedbackProvisioning = null;
        return credentials;
      })
      .catch((error) => {
        feedbackProvisioning = null;
        throw error;
      });
  }
  return feedbackProvisioning;
}

async function feedbackClient() {
  if (!S3_URL) {
    const error = new Error('the object store data path is not configured');
    error.status = 503;
    throw error;
  }
  const credentials = await feedbackCredentials();
  return createS3Client({
    endpoint: S3_URL,
    bucket: FEEDBACK_BUCKET,
    ...credentials,
  });
}

async function putFeedbackObject(res, req, key) {
  if (!validObjectKey(key)) {
    send(res, 400, { error: 'that is not an object key' });
    return;
  }
  const declared = Number(req.headers['content-length']);
  if (Number.isFinite(declared) && declared > MAX_OBJECT_BYTES) {
    res.on('finish', () => req.destroy());
    send(res, 413, { error: 'the screenshot is too large' });
    return;
  }
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_OBJECT_BYTES) {
      res.on('finish', () => req.destroy());
      send(res, 413, { error: 'the screenshot is too large' });
      return;
    }
    chunks.push(chunk);
  }
  const body = Buffer.concat(chunks);
  if (!body.length) {
    send(res, 400, { error: 'the screenshot is empty' });
    return;
  }
  const contentType = String(req.headers['content-type'] || 'application/octet-stream')
    .split(';')[0]
    .trim()
    .toLowerCase();
  const client = await feedbackClient();
  const { answer } = await client.put(key, body, contentType);
  if (!answer.ok) {
    const detail = await answer.text().catch(() => '');
    console.error(`[storage] feedback object refused: ${answer.status} ${detail.slice(0, 120)}`);
    send(res, 502, { error: 'the object store refused' });
    return;
  }
  send(res, 204);
}

async function getFeedbackObject(res, key) {
  if (!validObjectKey(key)) {
    send(res, 400, { error: 'that is not an object key' });
    return;
  }
  const client = await feedbackClient();
  const { answer } = await client.get(key);
  if (answer.status === 404) {
    send(res, 404, { error: 'no such object' });
    return;
  }
  if (!answer.ok || !answer.body) {
    send(res, 502, { error: 'the object store refused' });
    return;
  }
  const type = String(answer.headers.get('content-type') || 'application/octet-stream')
    .split(';')[0]
    .trim();
  const length = answer.headers.get('content-length');
  res.writeHead(200, { 'content-type': type, ...(length ? { 'content-length': length } : {}) });
  try {
    for await (const chunk of answer.body) res.write(Buffer.from(chunk));
    res.end();
  } catch (error) {
    console.error(`[storage] feedback object read failed: ${error.message}`);
    res.destroy();
  }
}

async function deleteFeedbackObject(res, key) {
  if (!validObjectKey(key)) {
    send(res, 400, { error: 'that is not an object key' });
    return;
  }
  const client = await feedbackClient();
  const { answer } = await client.delete(key);
  if (!answer.ok && answer.status !== 404) {
    send(res, 502, { error: 'the object store refused' });
    return;
  }
  send(res, 204);
}

async function listBuckets(res, namespace) {
  const { owner, buckets } = await memberBuckets(namespace);
  if (!owner) {
    send(res, 200, { ready: false, buckets: [] });
    return;
  }
  send(res, 200, { ready: true, buckets });
}

async function createBucket(res, namespace, req) {
  const body = await readBody(req);
  const label = String(body.label || '').trim().toLowerCase();
  if (!validLabel(label)) {
    send(res, 400, { error: `a bucket name is letters, digits and single dashes, up to ${MAX_LABEL}` });
    return;
  }
  if (label === DEFAULT_LABEL) {
    send(res, 409, { error: 'a bucket with that name already exists' });
    return;
  }
  // The label is bounded by the namespace: a name S3 rejects is worse than a refusal.
  if (label.length > labelBudget(namespace)) {
    send(res, 400, { error: `a bucket name is at most ${labelBudget(namespace)} characters here` });
    return;
  }
  // The state is read *inside* the lock: two creates that both saw no ownership
  // record before either had written one would each make a record, and a second
  // record makes the account fail closed for good.
  if (busy.has(namespace)) {
    send(res, 409, { error: 'another change to this storage is in progress' });
    return;
  }
  busy.add(namespace);
  try {
    // The policy is mounted by the gateway app; without it no bucket may be made.
    try {
      readQuotas();
    } catch {
      send(res, 503, { error: 'the storage policy is not published yet' });
      return;
    }
    const { owner, marker, buckets } = await memberBuckets(namespace);
    if (!owner) {
      send(res, 404, { error: 'this account has no storage yet' });
      return;
    }
    if (!withinLimit(buckets.length, LIMITS.buckets)) {
      send(res, 409, { error: `an account holds at most ${LIMITS.buckets} buckets` });
      return;
    }
    await provisionBucket(res, namespace, label, marker, buckets);
  } finally {
    busy.delete(namespace);
  }
}

async function provisionBucket(res, namespace, label, marker, buckets) {
  const name = bucketName(namespace, label);
  // One global namespace: `ann` naming a bucket `bob` would land on `user-ann-bob`,
  // which is ann-bob's own default bucket. An existing name is never adopted.
  if (buckets.some((bucket) => bucket.name === name)) {
    send(res, 409, { error: 'a bucket with that name already exists' });
    return;
  }
  const all = await listAll('ListBuckets');
  if (all.some((bucket) => bucket.globalAliases.includes(name))) {
    send(res, 409, { error: 'a bucket with that name already exists' });
    return;
  }

  // The account's ownership record is made on its first bucket and kept after:
  // every bucket this service creates carries its grant, which is what a later
  // request checks before it lists, opens or deletes the bucket again.
  let record = marker;
  if (!record) {
    const made = await admin('CreateKey', {
      method: 'POST',
      body: { name: markerKeyName(namespace), neverExpires: true },
    });
    record = { accessKeyId: made.accessKeyId };
  }

  const created = await admin('CreateBucket', { method: 'POST', body: { globalAlias: name } });
  try {
    await admin('UpdateBucket', { method: 'POST', query: { id: created.id }, body: { quotas: readQuotas() } });
    await admin('AllowBucketKey', {
      method: 'POST',
      body: { bucketId: created.id, accessKeyId: record.accessKeyId, permissions: { read: true } },
    });
  } catch (error) {
    await admin('DeleteBucket', { method: 'POST', query: { id: created.id } }).catch(() => {});
    throw error;
  }
  console.log(`[storage] created ${name}`);
  send(res, 201, { label, name });
}

async function deleteBucket(res, namespace, label) {
  if (busy.has(namespace)) {
    send(res, 409, { error: 'another change to this storage is in progress' });
    return;
  }
  busy.add(namespace);
  try {
    await removeBucket(res, namespace, label);
  } finally {
    busy.delete(namespace);
  }
}

async function removeBucket(res, namespace, label) {
  if (!label || label === DEFAULT_LABEL) {
    send(res, 400, { error: 'the default bucket cannot be deleted' });
    return;
  }
  const { bucket } = await bucketFor(namespace, label);
  const info = await admin('GetBucketInfo', { query: { globalAlias: bucket.name } });
  // The bucket goes first: Garage refuses a bucket that is not empty, and revoking
  // the credentials before that refusal would leave a bucket the member can no
  // longer open. Only once it is gone do the keys that opened it go with it.
  await admin('DeleteBucket', { method: 'POST', query: { id: info.id } });
  // `bucket.credentials` is the list the page showed: keys carrying both this
  // bucket's name and its local alias, which is what the service sets and an
  // operator's similarly named key does not. The account's lock is held, so no
  // credential can have been minted between the snapshot and the delete.
  for (const credential of bucket.credentials) {
    await admin('DeleteKey', { method: 'POST', query: { id: credential.accessKeyId } }).catch((error) => {
      console.error(`[storage] could not remove ${credential.accessKeyId}: ${error.message}`);
    });
  }
  console.log(`[storage] deleted ${bucket.name}`);
  send(res, 204);
}

async function createCredential(res, namespace, req) {
  const body = await readBody(req);
  const label = String(body.bucket || '').trim().toLowerCase();
  const name = String(body.name || '').trim().toLowerCase();
  if (!validCredentialName(name)) {
    send(res, 400, { error: 'a credential name is letters, digits and single dashes, up to 40' });
    return;
  }
  // The prefix is how the importer marks the keys it minted: a member may not
  // take it, or a crafted credential would look like one of them.
  if (name.startsWith('import-')) {
    send(res, 400, { error: 'credential names may not start with import-' });
    return;
  }
  const read = body.read === true;
  const write = body.write === true;
  if (!read && !write) {
    send(res, 400, { error: 'a credential needs read, write or both' });
    return;
  }
  const expiration = expiryFrom(body.expiresInDays);

  const { bucket } = await bucketFor(namespace, label);
  const info = await admin('GetBucketInfo', { query: { globalAlias: bucket.name } });
  const keyName = `${bucket.name}.${name}`;
  // The gateway accepts two keys with one name, and the storage page would then
  // show two rows the member cannot tell apart: a name is unique within its bucket.
  if (bucket.credentials.some((each) => each.label === name)) {
    send(res, 409, { error: 'a credential with that name already exists on this bucket' });
    return;
  }
  if (!withinLimit(bucket.credentials.length, LIMITS.credentials)) {
    send(res, 409, { error: `a bucket holds at most ${LIMITS.credentials} credentials` });
    return;
  }
  if (busy.has(namespace)) {
    send(res, 409, { error: 'another change to this storage is in progress' });
    return;
  }
  busy.add(namespace);

  // A key is created with its permissions and its name in one call; the gateway
  // mints the secret here and hands it back once, so it is returned to the portal now.
  let created;
  try {
    created = await admin('CreateKey', {
      method: 'POST',
      body: expiration ? { name: keyName, expiration } : { name: keyName, neverExpires: true },
    });
  } catch (error) {
    busy.delete(namespace);
    throw error;
  }
  try {
    await admin('AllowBucketKey', {
      method: 'POST',
      body: {
        bucketId: info.id,
        accessKeyId: created.accessKeyId,
        permissions: { read, write },
      },
    });
    // The short name the member's client uses: the gateway resolves a local alias
    // for the requesting key, so `s3.talos-cloud.local/photos` reaches their bucket.
    await admin('AddBucketAlias', {
      method: 'POST',
      body: { bucketId: info.id, localAlias: bucket.label, accessKeyId: created.accessKeyId },
    });
  } catch (error) {
    await admin('DeleteKey', { method: 'POST', query: { id: created.accessKeyId } }).catch(() => {});
    throw error;
  } finally {
    busy.delete(namespace);
  }
  console.log(`[storage] minted a credential on ${bucket.name}`);
  send(res, 201, {
    accessKeyId: created.accessKeyId,
    secretAccessKey: created.secretAccessKey,
    name,
    // What the client must put in the path: the bucket's label (`default` for the
    // default bucket), which is the local alias set above.
    bucket: bucket.label,
    read,
    write,
    expiration,
  });
}

// A short-lived write key on the member's default bucket, minted for the cloud
// importer. The importer reads no Secret: the admin token stays here, and the
// key it gets expires after a day and is deleted when the job ends.
// A capability revoked by its job at completion: the importer calls the revoke
// route at terminal state, so a copied value cannot mint keys after the job.
// Revocations are persisted on the state volume, so a restart does not reopen
// a finished job's capability.
const revokedCapabilities = new Map();

function loadRevokedCapabilities() {
  if (!REVOKED_FILE) return;
  let text;
  try {
    text = fs.readFileSync(REVOKED_FILE, 'utf8');
  } catch (error) {
    // Only a missing file is an empty initial state; an unreadable one must
    // not silently re-enable revoked capabilities.
    if (error.code === 'ENOENT') return;
    throw new Error(`cannot read ${REVOKED_FILE}: ${error.message}`);
  }
  let raw;
  try {
    raw = JSON.parse(text);
  } catch {
    throw new Error(`${REVOKED_FILE} is not valid JSON`);
  }
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`${REVOKED_FILE} is malformed`);
  }
  for (const [capability, at] of Object.entries(raw)) {
    if (typeof at !== 'number') throw new Error(`${REVOKED_FILE} has a malformed entry`);
    if (Date.now() - at < REVOCATION_RETENTION_MS) revokedCapabilities.set(capability, at);
  }
}

function saveRevokedCapabilities() {
  if (!REVOKED_FILE) return false;
  try {
    fs.mkdirSync(STATE_DIR, { recursive: true });
    const body = Object.fromEntries(revokedCapabilities);
    const temp = `${REVOKED_FILE}.${process.pid}.tmp`;
    fs.writeFileSync(temp, JSON.stringify(body));
    fs.renameSync(temp, REVOKED_FILE);
    return true;
  } catch (error) {
    console.error('[storage] could not persist revoked capabilities:', error.message);
    return false;
  }
}

function capabilityMatches(namespace, requestId, capability) {
  if (!IMPORT_CAPABILITY_KEY) return false;
  if (!/^[0-9a-f]{16,64}$/.test(String(requestId || ''))) return false;
  if (revokedCapabilities.has(String(capability || ''))) return false;
  // The capability also carries its own expiry and is rejected once expired.
  return capabilityValid(IMPORT_CAPABILITY_KEY, namespace, requestId, capability);
}

// Mint and revoke for the same capability run one after another: a mint that
// started before a revoke cannot land its key after the revocation took effect.
const capabilityOps = new Map();

function serialiseCapability(capability, run) {
  const key = String(capability || '');
  const previous = capabilityOps.get(key) || Promise.resolve();
  const current = previous.catch(() => {}).then(run);
  const tracked = current.then(
    (value) => {
      if (capabilityOps.get(key) === tracked) capabilityOps.delete(key);
      return value;
    },
    (error) => {
      if (capabilityOps.get(key) === tracked) capabilityOps.delete(key);
      throw error;
    },
  );
  // The caller awaits `tracked` for the error; the copy stored in the map and
  // the handler attached here never leave it as an unhandled rejection.
  tracked.catch(() => {});
  capabilityOps.set(key, tracked);
  return tracked;
}

async function revokeCapability(res, namespace, req) {
  const body = await readBody(req);
  return serialiseCapability(body.capability, () => revokeCapabilityLocked(res, namespace, body));
}

async function revokeCapabilityLocked(res, namespace, body) {
  const capability = String(body.capability || '');
  // A retry of a revocation already in memory is still accepted, so a failed
  // persistence can be retried until it lands.
  const already = revokedCapabilities.has(capability);
  if (!already && !capabilityMatches(namespace, String(body.requestId || ''), body.capability)) {
    send(res, 403, { error: 'this request has no capability to revoke' });
    return;
  }
  revokedCapabilities.set(capability, Date.now());
  if (!saveRevokedCapabilities()) {
    // Kept in memory and reported as not acknowledged: the worker retries.
    send(res, 503, { error: 'the revocation could not be persisted' });
    return;
  }
  send(res, 204);
}

// An import destination path: any non-empty segments, no traversal, no
// backslash or control characters — distinct from validObjectKey, which is the
// feedback-attachment UUID.png validator.
function validImportKey(value) {
  const text = String(value || '');
  if (!text || text.length > 1024) return false;
  if (text.startsWith('/') || text.endsWith('/')) return false;
  const segments = text.split('/');
  return segments.every(
    (segment) => segment && segment !== '.' && segment !== '..' && !/[\\\x00-\x1f]/.test(segment),
  );
}

// Whether an object key already exists in the member's default bucket: an
// ephemeral read key is minted for the probe and removed again straight away.
// The importer holds a write-only key, so only this service can answer it.
async function objectExists(res, namespace, req) {
  const body = await readBody(req);
  if (!capabilityMatches(namespace, String(body.requestId || ''), body.capability)) {
    send(res, 403, { error: 'this request has no capability for object checks' });
    return;
  }
  const key = String(body.key || '');
  if (!validImportKey(key)) {
    send(res, 400, { error: 'that is not an import object key' });
    return;
  }
  if (!S3_URL) {
    send(res, 503, { error: 'the S3 endpoint is not configured' });
    return;
  }
  const { bucket } = await bucketFor(namespace, '');
  const info = await admin('GetBucketInfo', { query: { globalAlias: bucket.name } });
  const probeName = `${bucket.name}.import-probe-${crypto.randomBytes(4).toString('hex')}`;
  const created = await admin('CreateKey', {
    method: 'POST',
    body: { name: probeName, expiration: expiryFrom(1) },
  });
  let exists = false;
  let etag = '';
  try {
    await admin('AllowBucketKey', {
      method: 'POST',
      body: {
        bucketId: info.id,
        accessKeyId: created.accessKeyId,
        permissions: { read: true, write: false },
      },
    });
    const base = new URL(S3_URL);
    const path = objectPath(bucket.name, key);
    const headers = signV4({
      method: 'HEAD',
      host: base.host,
      path,
      accessKeyId: created.accessKeyId,
      secretAccessKey: created.secretAccessKey,
    });
    const answer = await fetch(`${base.protocol}//${base.host}${path}`, { method: 'HEAD', headers });
    // Only a 404 proves absence; an auth or server failure must never be read
    // as "nothing there" or the worker would overwrite an existing object.
    if (answer.status === 404) {
      exists = false;
    } else if (answer.ok) {
      exists = true;
      etag = (answer.headers && answer.headers.get && answer.headers.get('etag')) || '';
    } else {
      throw Object.assign(new Error(`object probe answered ${answer.status}`), { status: 502 });
    }
  } finally {
    await admin('DeleteKey', { method: 'POST', query: { id: created.accessKeyId } }).catch(() => {});
  }
  send(res, 200, { exists, etag });
}

async function createImportCredential(res, namespace, req) {
  const body = await readBody(req);
  return serialiseCapability(body.capability, () => issueImportCredential(res, namespace, body));
}

async function issueImportCredential(res, namespace, body) {
  const name = String(body.name || '').trim().toLowerCase();
  if (!validCredentialName(name)) {
    send(res, 400, { error: 'a credential name is letters, digits and single dashes, up to 40' });
    return;
  }
  const requestId = String(body.requestId || '');
  if (!/^[0-9a-f]{16,64}$/.test(requestId) || !name.startsWith(`import-${requestId}-`)) {
    send(res, 400, { error: 'an import credential name starts with import-<requestId>-' });
    return;
  }
  if (!capabilityMatches(namespace, requestId, body.capability)) {
    send(res, 403, { error: 'this request has no capability for an import credential' });
    return;
  }
  const { bucket } = await bucketFor(namespace, '');
  const info = await admin('GetBucketInfo', { query: { globalAlias: bucket.name } });
  const keyName = `${bucket.name}.${name}`;
  if (bucket.credentials.some((each) => each.label === name)) {
    send(res, 409, { error: 'a credential with that name already exists on this bucket' });
    return;
  }
  if (!withinLimit(bucket.credentials.length, LIMITS.credentials)) {
    send(res, 409, { error: `a bucket holds at most ${LIMITS.credentials} credentials` });
    return;
  }
  if (busy.has(namespace)) {
    send(res, 409, { error: 'another change to this storage is in progress' });
    return;
  }
  busy.add(namespace);
  let created;
  try {
    created = await admin('CreateKey', {
      method: 'POST',
      body: { name: keyName, expiration: expiryFrom(1) },
    });
  } catch (error) {
    busy.delete(namespace);
    throw error;
  }
  try {
    await admin('AllowBucketKey', {
      method: 'POST',
      body: {
        bucketId: info.id,
        accessKeyId: created.accessKeyId,
        // Uploads only: the importer never reads the member's existing objects.
        permissions: { read: false, write: true },
      },
    });
    await admin('AddBucketAlias', {
      method: 'POST',
      body: { bucketId: info.id, localAlias: bucket.label, accessKeyId: created.accessKeyId },
    });
  } catch (error) {
    await admin('DeleteKey', { method: 'POST', query: { id: created.accessKeyId } }).catch(() => {});
    throw error;
  } finally {
    busy.delete(namespace);
  }
  console.log(`[storage] minted an import credential on ${bucket.name}`);
  send(res, 201, {
    accessKeyId: created.accessKeyId,
    secretAccessKey: created.secretAccessKey,
    bucket: bucket.name,
    name,
  });
}

async function revealCredential(res, namespace, accessKeyId) {
  const { buckets } = await memberBuckets(namespace);
  const credential = buckets
    .flatMap((bucket) => bucket.credentials.map((each) => ({ ...each, bucket })))
    .find((each) => each.accessKeyId === accessKeyId);
  if (!credential) {
    send(res, 404, { error: 'no such credential' });
    return;
  }
  const key = await admin('GetKeyInfo', { query: { id: accessKeyId, showSecretKey: true } });
  send(res, 200, {
    accessKeyId,
    secretAccessKey: key && key.secretAccessKey ? key.secretAccessKey : null,
    bucket: credential.bucket.label,
  });
}

async function deleteCredential(res, namespace, accessKeyId, { onlyImport = false, capability, requestId } = {}) {
  const { buckets } = await memberBuckets(namespace);
  const credential = buckets
    .flatMap((bucket) => bucket.credentials.map((each) => ({ ...each, bucket })))
    .find((each) => each.accessKeyId === accessKeyId);
  // Deleting a key removes it from every bucket at once, so an id this member
  // does not own must never reach the gateway.
  if (!credential) {
    send(res, 404, { error: 'no such credential' });
    return;
  }
  // The importer's narrower token may remove only the keys this service minted
  // for that namespace and request — provenance from the mint record, not the label.
  if (onlyImport) {
    // Provenance is durable: the mint route is the only one that may take the
    // `import-` prefix (members are refused it), and the capability binds the
    // delete to the member and job — so a restart does not strand a key.
    if (
      !String(credential.label || '').startsWith(`import-${String(requestId || '')}-`) ||
      !capabilityMatches(namespace, requestId, capability)
    ) {
      send(res, 403, { error: 'this token can only remove its own import credentials' });
      return;
    }
  }
  await admin('DeleteKey', { method: 'POST', query: { id: accessKeyId } });
  console.log('[storage] removed a credential');
  send(res, 204);
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');

  if (url.pathname === '/healthz') {
    res.writeHead(200, { 'content-type': 'text/plain' });
    res.end('ok');
    return;
  }

  const buckets = /^\/accounts\/([^/]+)\/buckets$/.exec(url.pathname);
  const oneBucket = /^\/accounts\/([^/]+)\/buckets\/([^/]+)$/.exec(url.pathname);
  const credentials = /^\/accounts\/([^/]+)\/credentials$/.exec(url.pathname);
  const oneCredential = /^\/accounts\/([^/]+)\/credentials\/([^/]+)$/.exec(url.pathname);
  const importCredential = /^\/accounts\/([^/]+)\/import-credential$/.exec(url.pathname);
  const importRevoke = /^\/accounts\/([^/]+)\/import-capability\/revoke$/.exec(url.pathname);
  const importExists = /^\/accounts\/([^/]+)\/import-exists$/.exec(url.pathname);
  const feedbackObject = /^\/feedback\/objects\/([^/]+)$/.exec(url.pathname);
  if (!buckets && !oneBucket && !credentials && !oneCredential && !importCredential && !importRevoke && !importExists && !feedbackObject) {
    send(res, 404, { error: 'not found' });
    return;
  }

  const offered = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  const sameToken = (expected) =>
    Boolean(expected) &&
    offered.length === expected.length &&
    crypto.timingSafeEqual(Buffer.from(offered), Buffer.from(expected));
  const fullAccess = sameToken(TOKEN);
  const importerAccess = !fullAccess && sameToken(IMPORT_TOKEN);
  if (!fullAccess && !importerAccess) {
    send(res, 401, { error: 'not allowed' });
    return;
  }
  if (importerAccess) {
    const allowedImporterRoute =
      (buckets && req.method === 'GET') ||
      (importCredential && req.method === 'POST') ||
      (importRevoke && req.method === 'POST') ||
      (importExists && req.method === 'POST') ||
      (oneCredential && req.method === 'DELETE');
    if (!allowedImporterRoute) {
      send(res, 403, { error: 'this token is not allowed to do that' });
      return;
    }
  }

  if (feedbackObject) {
    const key = decode(feedbackObject[1]);
    try {
      if (req.method === 'PUT') return await putFeedbackObject(res, req, key);
      if (req.method === 'GET') return await getFeedbackObject(res, key);
      if (req.method === 'DELETE') return await deleteFeedbackObject(res, key);
      send(res, 405, { error: 'use GET, PUT or DELETE' });
      return;
    } catch (error) {
      fail(res, error);
      return;
    }
  }

  const namespace = decode(
    (buckets || oneBucket || credentials || oneCredential || importCredential || importRevoke || importExists)[1],
  );
  if (!validNamespace(namespace)) {
    send(res, 400, { error: 'that is not a namespace' });
    return;
  }

  try {
    if (buckets) {
      if (req.method === 'GET') {
        if (importerAccess) {
          // Bound to the member's job by its capability, and minimal: usage of
          // the default bucket only — no credential ids, labels or other buckets.
          if (
            !capabilityMatches(
              namespace,
              req.headers['x-import-request'],
              req.headers['x-import-capability'],
            )
          ) {
            send(res, 403, { error: 'this request has no capability for account usage' });
            return;
          }
          const { owner, buckets: owned } = await memberBuckets(namespace);
          if (!owner) {
            send(res, 200, { ready: false, buckets: [] });
            return;
          }
          const first =
            owned.find((entry) => entry.name === defaultBucketName(namespace)) ||
            owned.find((entry) => entry.label === DEFAULT_LABEL) ||
            owned[0];
          send(res, 200, {
            ready: true,
            buckets: first
              ? [{ name: first.name, label: first.label, bytes: first.bytes, quota: first.quota }]
              : [],
          });
          return;
        }
        return await listBuckets(res, namespace);
      }
      if (req.method === 'POST') return await createBucket(res, namespace, req);
      send(res, 405, { error: 'use GET or POST' });
      return;
    }
    if (oneBucket) {
      if (req.method === 'DELETE') {
        const label = decode(oneBucket[2]);
        if (label === null) {
          send(res, 400, { error: 'that is not a bucket name' });
          return;
        }
        return await deleteBucket(res, namespace, label);
      }
      send(res, 405, { error: 'use DELETE' });
      return;
    }
    if (credentials) {
      if (req.method === 'POST') return await createCredential(res, namespace, req);
      send(res, 405, { error: 'use POST' });
      return;
    }
    if (importCredential) {
      if (req.method === 'POST') return await createImportCredential(res, namespace, req);
      send(res, 405, { error: 'use POST' });
      return;
    }
    if (importRevoke) {
      if (req.method === 'POST') return await revokeCapability(res, namespace, req);
      send(res, 405, { error: 'use POST' });
      return;
    }
    if (importExists) {
      if (req.method === 'POST') return await objectExists(res, namespace, req);
      send(res, 405, { error: 'use POST' });
      return;
    }
    const id = decode(oneCredential[2]);
    if (id === null) {
      send(res, 400, { error: 'that is not a credential' });
      return;
    }
    if (req.method === 'GET') return await revealCredential(res, namespace, id);
    if (req.method === 'DELETE') {
      return await deleteCredential(res, namespace, id, {
        onlyImport: importerAccess,
        capability: req.headers['x-import-capability'],
        requestId: req.headers['x-import-request'],
      });
    }
    send(res, 405, { error: 'use GET or DELETE' });
  } catch (error) {
    fail(res, error);
  }
});

loadRevokedCapabilities();

if (require.main === module) {
  server.listen(PORT, () => console.log(`[storage] listening on ${PORT}`));
}

module.exports = { bucketName, defaultBucketName, inNamespace, labelOf, quotaFor, validLabel, validCredentialName, validNamespace, validObjectKey, validImportKey, withinLimit, labelBudget, LIMITS, MAX_NAME, MAX_LABEL, MAX_CREDENTIAL, DEFAULT_LABEL, FEEDBACK_BUCKET, FEEDBACK_KEY, FEEDBACK_MARKER, MAX_OBJECT_BYTES };
