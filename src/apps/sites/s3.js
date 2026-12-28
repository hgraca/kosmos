// The smallest S3 client the storage service needs: SigV4-signed object PUT,
// GET and DELETE against Garage in path style, with Node's crypto alone.
const crypto = require('node:crypto');

function sha256Hex(data) {
  return crypto.createHash('sha256').update(data).digest('hex');
}

function hmac(key, data) {
  return crypto.createHmac('sha256', key).update(data).digest();
}

// 20260101T000000Z — the fixed shape SigV4 timestamps carry.
function amzDateOf(date) {
  return new Date(date).toISOString().replace(/[:-]|\.\d{3}/g, '');
}

function encodeSegment(value) {
  return encodeURIComponent(value).replace(/[!'()*]/g, (char) =>
    `%${char.charCodeAt(0).toString(16).toUpperCase()}`,
  );
}

/**
 * Signs one S3 request with AWS Signature Version 4 and returns the headers to
 * send with it. `path` is the already-encoded canonical URI (path style).
 */
function signV4({
  method,
  host,
  path,
  query = '',
  headers = {},
  payload = Buffer.alloc(0),
  region = 'talos-cloud',
  service = 's3',
  accessKeyId,
  secretAccessKey,
  date = new Date(),
}) {
  const amzDate = amzDateOf(date);
  const dateStamp = amzDate.slice(0, 8);
  const payloadHash = sha256Hex(payload);

  const toSign = {
    host,
    'x-amz-content-sha256': payloadHash,
    'x-amz-date': amzDate,
  };
  for (const [name, value] of Object.entries(headers)) {
    toSign[name.toLowerCase()] = String(value).trim();
  }
  const names = Object.keys(toSign).sort();
  const canonicalHeaders = names.map((name) => `${name}:${toSign[name]}\n`).join('');
  const signedHeaders = names.join(';');
  const canonicalRequest = [
    method.toUpperCase(),
    path,
    query,
    canonicalHeaders,
    signedHeaders,
    payloadHash,
  ].join('\n');

  const scope = `${dateStamp}/${region}/${service}/aws4_request`;
  const stringToSign = [
    'AWS4-HMAC-SHA256',
    amzDate,
    scope,
    sha256Hex(canonicalRequest),
  ].join('\n');
  const signingKey = hmac(
    hmac(hmac(hmac(`AWS4${secretAccessKey}`, dateStamp), region), service),
    'aws4_request',
  );
  const signature = crypto
    .createHmac('sha256', signingKey)
    .update(stringToSign, 'utf8')
    .digest('hex');

  return {
    ...Object.fromEntries(Object.entries(toSign).filter(([name]) => name !== 'host')),
    host,
    authorization:
      `AWS4-HMAC-SHA256 Credential=${accessKeyId}/${scope}, ` +
      `SignedHeaders=${signedHeaders}, Signature=${signature}`,
  };
}

function objectPath(bucket, key) {
  return `/${encodeSegment(bucket)}/${String(key).split('/').map(encodeSegment).join('/')}`;
}

function createS3Client({
  endpoint,
  bucket,
  region = 'talos-cloud',
  accessKeyId,
  secretAccessKey,
  fetchImpl = fetch,
}) {
  const base = new URL(endpoint);
  const request = async (method, key, { body, contentType } = {}) => {
    const payload = body === undefined ? Buffer.alloc(0) : Buffer.isBuffer(body) ? body : Buffer.from(body);
    const path = objectPath(bucket, key);
    const headers = signV4({
      method,
      host: base.host,
      path,
      headers: contentType ? { 'content-type': contentType } : {},
      payload,
      region,
      accessKeyId,
      secretAccessKey,
    });
    const answer = await fetchImpl(`${base.protocol}//${base.host}${path}`, {
      method,
      headers,
      ...(method.toUpperCase() === 'PUT' ? { body: payload } : {}),
    });
    return { path, answer };
  };
  return {
    put: (key, body, contentType) => request('PUT', key, { body, contentType }),
    get: (key) => request('GET', key),
    delete: (key) => request('DELETE', key),
  };
}

module.exports = { signV4, objectPath, amzDateOf, createS3Client, sha256Hex };
