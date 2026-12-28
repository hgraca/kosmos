// A tiny SigV4 client for the gateway tests, plus admin helpers.
const http = require('node:http');
const { sha256Hex, canonicalQuery, signRequest } = require('../sigv4');

function s3Request({
  port,
  method,
  path,
  query = '',
  headers = {},
  body = null,
  credentials,
  region = 'talos-cloud',
  host = '127.0.0.1',
}) {
  const payloadHash = sha256Hex(body || '');
  const outgoingHeaders = { ...headers };
  if (body !== null && outgoingHeaders['content-length'] === undefined) {
    outgoingHeaders['content-length'] = String(Buffer.byteLength(body));
  }
  const signed = signRequest({
    method,
    host: `${host}:${port}`,
    path,
    query: canonicalQuery(query),
    headers: outgoingHeaders,
    payloadHash,
    region,
    accessKeyId: credentials.accessKeyId,
    secretAccessKey: credentials.secretAccessKey,
  });
  const requestPath = `${path}${query ? `?${canonicalQuery(query)}` : ''}`;
  return new Promise((resolve, reject) => {
    const request = http.request({ host, port, path: requestPath, method, headers: signed }, (response) => {
      const chunks = [];
      response.on('data', (chunk) => chunks.push(chunk));
      response.on('end', () => {
        const buffer = Buffer.concat(chunks);
        resolve({
          status: response.statusCode,
          headers: response.headers,
          buffer,
          body: buffer.toString('utf8'),
        });
      });
    });
    request.on('error', reject);
    if (body !== null) request.end(body);
    else request.end();
  });
}

async function adminRequest(port, endpoint, body = {}, token = 'admin-token') {
  const answer = await fetch(`http://127.0.0.1:${port}/v2/${endpoint}`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify(body),
  });
  const text = await answer.text();
  let json = null;
  if (text) {
    try {
      json = JSON.parse(text);
    } catch {
      json = null;
    }
  }
  return { status: answer.status, text, json };
}

module.exports = { s3Request, adminRequest };
