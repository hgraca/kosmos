// SigV4 signing for the gateway's upstream calls and verification for member
// requests. Only the header-authenticated form is supported; presigned URLs are
// refused by the S3 handler.
const crypto = require('node:crypto');

function sha256Hex(data) {
  return crypto.createHash('sha256').update(data).digest('hex');
}

function hmac(key, data) {
  return crypto.createHmac('sha256', key).update(data).digest();
}

function amzDateOf(date) {
  return new Date(date).toISOString().replace(/[:-]|\.\d{3}/g, '');
}

function encodeSegment(value) {
  return encodeURIComponent(value).replace(/[!'()*]/g, (char) =>
    `%${char.charCodeAt(0).toString(16).toUpperCase()}`,
  );
}

function encodeQueryComponent(value) {
  return encodeURIComponent(value).replace(/[!'()*]/g, (char) =>
    `%${char.charCodeAt(0).toString(16).toUpperCase()}`,
  );
}

function decodeQueryComponent(value) {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

// AWS canonical query: decode each pair, RFC3986-encode it, then sort the
// encoded pairs; `key=` for a bare name.
function canonicalQuery(rawQuery) {
  if (!rawQuery) return '';
  const pairs = String(rawQuery)
    .split('&')
    .filter((pair) => pair.length > 0)
    .map((pair) => {
      const at = pair.indexOf('=');
      const key = at === -1 ? pair : pair.slice(0, at);
      const value = at === -1 ? '' : pair.slice(at + 1);
      return { key: encodeQueryComponent(decodeQueryComponent(key)), value: encodeQueryComponent(decodeQueryComponent(value)) };
    });
  pairs.sort((left, right) =>
    left.key === right.key ? (left.value < right.value ? -1 : left.value > right.value ? 1 : 0) : left.key < right.key ? -1 : 1,
  );
  return pairs.map(({ key, value }) => `${key}=${value}`).join('&');
}

function canonicalHeaderValue(value) {
  return String(value).trim().replace(/[ \t]+/g, ' ');
}

function headerValue(headers, name) {
  const value = headers[name];
  if (Array.isArray(value)) return value.map(canonicalHeaderValue).join(',');
  return value === undefined ? '' : canonicalHeaderValue(value);
}

function signingKey(secretAccessKey, dateStamp, region, service = 's3') {
  return hmac(hmac(hmac(hmac(`AWS4${secretAccessKey}`, dateStamp), region), service), 'aws4_request');
}

function buildAuthorization({
  method,
  path,
  query,
  headers,
  signedHeaderNames,
  payloadHash,
  date,
  region,
  service = 's3',
  accessKeyId,
  secretAccessKey,
}) {
  const amzDate = amzDateOf(date);
  const dateStamp = amzDate.slice(0, 8);
  const names = [...signedHeaderNames].sort();
  const canonicalHeaders = names.map((name) => `${name}:${headerValue(headers, name)}\n`).join('');
  const signedHeaders = names.join(';');
  const canonicalRequest = [method.toUpperCase(), path, query, canonicalHeaders, signedHeaders, payloadHash].join('\n');
  const scope = `${dateStamp}/${region}/${service}/aws4_request`;
  const stringToSign = ['AWS4-HMAC-SHA256', amzDate, scope, sha256Hex(canonicalRequest)].join('\n');
  const signature = crypto
    .createHmac('sha256', signingKey(secretAccessKey, dateStamp, region, service))
    .update(stringToSign, 'utf8')
    .digest('hex');
  return {
    amzDate,
    signedHeaders,
    authorization: `AWS4-HMAC-SHA256 Credential=${accessKeyId}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`,
  };
}

// Signs an upstream request. The returned headers include every signed header.
function signRequest({
  method,
  host,
  path,
  query = '',
  headers = {},
  payloadHash,
  region,
  service = 's3',
  accessKeyId,
  secretAccessKey,
  date = new Date(),
}) {
  const amzDate = amzDateOf(date);
  const outgoing = {
    ...headers,
    host,
    'x-amz-content-sha256': payloadHash,
    'x-amz-date': amzDate,
  };
  const signed = buildAuthorization({
    method,
    path,
    query,
    headers: outgoing,
    signedHeaderNames: Object.keys(outgoing),
    payloadHash,
    date,
    region,
    service,
    accessKeyId,
    secretAccessKey,
  });
  return {
    ...outgoing,
    authorization: signed.authorization,
  };
}

function parseAuthorization(header) {
  const text = String(header || '');
  const match = /^AWS4-HMAC-SHA256\s+(.*)$/.exec(text);
  if (!match) return null;
  const parts = {};
  for (const piece of match[1].split(',')) {
    const at = piece.indexOf('=');
    if (at === -1) return null;
    parts[piece.slice(0, at).trim()] = piece.slice(at + 1).trim();
  }
  const credential = /^([^/]+)\/([^/]+)\/([^/]+)\/([^/]+)\/aws4_request$/.exec(parts.Credential || '');
  if (!credential || credential[4] !== 's3') return null;
  const signedHeaderNames = String(parts.SignedHeaders || '')
    .split(';')
    .filter(Boolean);
  if (signedHeaderNames.length === 0 || !parts.Signature) return null;
  if (!signedHeaderNames.includes('host')) return null;
  return {
    accessKeyId: credential[1],
    dateStamp: credential[2],
    region: credential[3],
    service: credential[4],
    signedHeaderNames,
    signature: parts.Signature.toLowerCase(),
  };
}

function verifySignature({ method, path, query, headers, parsed, payloadHash, secretAccessKey, now = Date.now() }) {
  if (!parsed) return false;
  if (parsed.service !== 's3') return false;
  const amzDate = headerValue(headers, 'x-amz-date');
  if (!/^\d{8}T\d{6}Z$/.test(amzDate)) return false;
  if (amzDate.slice(0, 8) !== parsed.dateStamp) return false;
  // A request signed more than fifteen minutes from now (in either direction)
  // is refused; replay windows are the caller's concern otherwise.
  const when = Date.parse(
    `${amzDate.slice(0, 4)}-${amzDate.slice(4, 6)}-${amzDate.slice(6, 8)}T${amzDate.slice(9, 11)}:${amzDate.slice(11, 13)}:${amzDate.slice(13, 15)}Z`,
  );
  if (!Number.isFinite(when) || Math.abs(now - when) > 15 * 60 * 1000) return false;
  const computed = buildAuthorization({
    method,
    path,
    query,
    headers,
    signedHeaderNames: parsed.signedHeaderNames,
    payloadHash,
    date: new Date(when),
    region: parsed.region,
    service: parsed.service,
    accessKeyId: parsed.accessKeyId,
    secretAccessKey,
  }).authorization;
  const expected = /Signature=([0-9a-f]+)$/.exec(computed);
  if (!expected) return false;
  const left = Buffer.from(expected[1]);
  const right = Buffer.from(parsed.signature);
  return left.length === right.length && crypto.timingSafeEqual(left, right);
}

function validPayloadHash(value) {
  return value === 'UNSIGNED-PAYLOAD' || /^[0-9a-f]{64}$/.test(String(value || ''));
}

module.exports = {
  sha256Hex,
  hmac,
  amzDateOf,
  encodeSegment,
  canonicalQuery,
  canonicalHeaderValue,
  headerValue,
  signRequest,
  parseAuthorization,
  verifySignature,
  validPayloadHash,
};
