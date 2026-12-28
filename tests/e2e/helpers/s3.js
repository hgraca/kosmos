// S3 access checks for the e2e suite.
//
// The object store is not a browser surface, but the permission matrix makes a
// claim about it (a member reads and writes their own bucket and nothing else),
// so it is asserted here rather than left to a manual curl. Requests are signed
// with AWS SigV4 using node's crypto; the gateway's region is `talos-cloud`.

const crypto = require('node:crypto');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

// The suite runs from tests/e2e; the cluster credentials live at the repo root.
const KUBECONFIG = path.resolve(__dirname, '../../../.kube/config');

const S3_HOST = 's3.talos-cloud.local';
const REGION = 'talos-cloud';
const SERVICE = 's3';

function sha256Hex(data) {
  return crypto.createHash('sha256').update(data, 'utf8').digest('hex');
}

function hmac(key, data) {
  return crypto.createHmac('sha256', key).update(data, 'utf8').digest();
}

/** Reads a user's S3 key from the cluster: the seed stores it per user. */
function s3Credentials(slug) {
  const read = (key) =>
    execFileSync(
      'kubectl',
      [
        '--kubeconfig',
        KUBECONFIG,
        '-n',
        'talos-cloud',
        'get',
        'secret',
        `s3-member-${slug}`,
        '-o',
        `jsonpath={.data.${key}}`,
      ],
      { encoding: 'utf8' },
    ).trim();

  const decode = (b64) => Buffer.from(b64, 'base64').toString('utf8');
  return {
    accessKey: decode(read('access-key-id')),
    secretKey: decode(read('secret-access-key')),
    bucket: decode(read('bucket')),
  };
}

/**
 * Lists a bucket with a signed request.
 *
 * @returns {Promise<import('@playwright/test').APIResponse>}
 */
async function listBucket(request, bucket, { accessKey, secretKey }) {
  const now = new Date();
  const amzDate = now.toISOString().replace(/[:-]|\.\d{3}/g, ''); // 20260101T000000Z
  const dateStamp = amzDate.slice(0, 8);
  const path = `/${bucket}/`;
  const payloadHash = 'UNSIGNED-PAYLOAD';

  const canonicalHeaders = `host:${S3_HOST}\nx-amz-content-sha256:${payloadHash}\nx-amz-date:${amzDate}\n`;
  const signedHeaders = 'host;x-amz-content-sha256;x-amz-date';
  const canonicalRequest = ['GET', path, '', canonicalHeaders, signedHeaders, payloadHash].join('\n');

  const scope = `${dateStamp}/${REGION}/${SERVICE}/aws4_request`;
  const stringToSign = ['AWS4-HMAC-SHA256', amzDate, scope, sha256Hex(canonicalRequest)].join('\n');

  const signingKey = hmac(
    hmac(hmac(hmac(`AWS4${secretKey}`, dateStamp), REGION), SERVICE),
    'aws4_request',
  );
  const signature = crypto.createHmac('sha256', signingKey).update(stringToSign, 'utf8').digest('hex');

  return request.get(`https://${S3_HOST}${path}`, {
    failOnStatusCode: false,
    headers: {
      host: S3_HOST,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
      Authorization: `AWS4-HMAC-SHA256 Credential=${accessKey}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`,
    },
  });
}

function signedHeaders(method, path, payloadHash, { accessKey, secretKey }) {
  const now = new Date();
  const amzDate = now.toISOString().replace(/[:-]|\.\d{3}/g, ''); // 20260101T000000Z
  const dateStamp = amzDate.slice(0, 8);
  const canonicalHeaders = `host:${S3_HOST}\nx-amz-content-sha256:${payloadHash}\nx-amz-date:${amzDate}\n`;
  const signed = 'host;x-amz-content-sha256;x-amz-date';
  const canonicalRequest = [method, path, '', canonicalHeaders, signed, payloadHash].join('\n');
  const scope = `${dateStamp}/${REGION}/${SERVICE}/aws4_request`;
  const stringToSign = ['AWS4-HMAC-SHA256', amzDate, scope, sha256Hex(canonicalRequest)].join('\n');
  const signingKey = hmac(
    hmac(hmac(hmac(`AWS4${secretKey}`, dateStamp), REGION), SERVICE),
    'aws4_request',
  );
  const signature = crypto.createHmac('sha256', signingKey).update(stringToSign, 'utf8').digest('hex');
  return {
    host: S3_HOST,
    'x-amz-content-sha256': payloadHash,
    'x-amz-date': amzDate,
    Authorization: `AWS4-HMAC-SHA256 Credential=${accessKey}/${scope}, SignedHeaders=${signed}, Signature=${signature}`,
  };
}

function s3Request(request, method, path, { accessKey, secretKey, body = '' }) {
  const payloadHash = sha256Hex(body);
  return request.fetch(`https://${S3_HOST}${path}`, {
    method,
    failOnStatusCode: false,
    headers: signedHeaders(method, path, payloadHash, { accessKey, secretKey }),
    ...(method === 'PUT' ? { data: body } : {}),
  });
}

/** Writes an object straight into a bucket. */
function putObject(request, bucket, key, body, creds) {
  return s3Request(request, 'PUT', `/${bucket}/${key}`, { ...creds, body });
}

/** Deletes an object straight from a bucket. */
function deleteObject(request, bucket, key, creds) {
  return s3Request(request, 'DELETE', `/${bucket}/${key}`, { ...creds, body: '' });
}

module.exports = { s3Credentials, listBucket, putObject, deleteObject, S3_HOST };
