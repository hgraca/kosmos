// The object backend behind the gateway: Garage in local and demo, Hetzner
// Object Storage through its S3 API in staging and prod. Every request the
// gateway forwards is re-signed with the backend's own credential.
const http = require('node:http');
const https = require('node:https');
const { HttpError } = require('./store');
const { signRequest, sha256Hex, canonicalQuery } = require('./sigv4');

function send(url, { method, headers = {}, body = null, streamIn = null }) {
  return new Promise((resolve, reject) => {
    const transport = url.protocol === 'https:' ? https : http;
    const request = transport.request(url, { method, headers }, (response) => {
      resolve({ response, request });
    });
    request.on('error', reject);
    if (streamIn) {
      streamIn.on('error', (error) => request.destroy(error));
      streamIn.pipe(request);
    } else if (body) {
      request.end(body);
    } else {
      request.end();
    }
  });
}

async function readResponse(response) {
  const chunks = [];
  for await (const chunk of response) chunks.push(chunk);
  return Buffer.concat(chunks);
}

function endpointUrl(endpoint, path, query) {
  const raw = String(endpoint || '').trim();
  // The environment's S3 endpoint is a hostname; only a bare host needs a scheme.
  const withScheme = /^[a-z][a-z0-9+.-]*:\/\//i.test(raw) ? raw : `https://${raw}`;
  const url = new URL(withScheme);
  url.pathname = path;
  url.search = query ? `?${query}` : '';
  url.hash = '';
  return url;
}

class Upstream {
  constructor(config) {
    this.config = config;
    this.backend = config.backend;
    this.endpoint = this.backend === 'hetzner' ? config.hetzner.endpoint : config.garage.s3Url;
    this.region = this.backend === 'hetzner' ? config.hetzner.region : config.garage.region;
    this.credentials = null;
    this.preparing = null;
  }

  async ready() {
    if (this.credentials) return this.credentials;
    if (!this.preparing) {
      this.preparing = this.prepare().then(
        (credentials) => {
          this.credentials = credentials;
          this.preparing = null;
          return credentials;
        },
        (error) => {
          this.preparing = null;
          throw error;
        },
      );
    }
    return this.preparing;
  }

  async prepare() {
    if (this.backend === 'hetzner') {
      const { accessKeyId, secretAccessKey } = this.config.hetzner;
      if (!accessKeyId || !secretAccessKey) {
        throw new Error('the Hetzner object storage credentials are not configured');
      }
      return { accessKeyId, secretAccessKey };
    }
    const upstreamName = this.config.garage.upstreamKeyName;
    const keys = await this.garageListKeys();
    const named = keys.filter((key) => key.name === upstreamName);
    if (named.length > 1) {
      throw new Error(`${named.length} Garage keys are named ${upstreamName}; refusing to choose one`);
    }
    if (named.length === 1) {
      const info = await this.garageAdminJson('GetKeyInfo', {
        query: { id: named[0].accessKeyId, showSecretKey: true },
      });
      if (!info || !info.secretAccessKey) {
        throw new Error(`Garage key ${upstreamName} has no readable secret`);
      }
      return { accessKeyId: named[0].accessKeyId, secretAccessKey: info.secretAccessKey };
    }
    const created = await this.garageAdminJson('CreateKey', {
      body: { name: upstreamName, neverExpires: true },
    });
    if (!created || !created.accessKeyId || !created.secretAccessKey) {
      throw new Error(`Garage did not return a secret for ${upstreamName}`);
    }
    return { accessKeyId: created.accessKeyId, secretAccessKey: created.secretAccessKey };
  }

  async garageAdmin(endpoint, { query = {}, body, method } = {}) {
    const url = new URL(`/v2/${endpoint}`, this.config.garage.adminUrl);
    for (const [key, value] of Object.entries(query)) {
      if (value !== undefined && value !== null) url.searchParams.set(key, String(value));
    }
    const verb = method || (body === undefined ? 'GET' : 'POST');
    const token = this.config.garage.adminToken;
    const headers = { authorization: `Bearer ${token}` };
    let payload = null;
    if (body !== undefined) {
      payload = Buffer.from(JSON.stringify(body));
      headers['content-type'] = 'application/json';
      headers['content-length'] = String(payload.length);
    }
    const { response } = await send(url, { method: verb, headers, body: payload });
    const buffer = await readResponse(response);
    return { status: response.statusCode, text: buffer.toString('utf8') };
  }

  async garageAdminJson(endpoint, options = {}) {
    const answer = await this.garageAdmin(endpoint, options);
    if (answer.status === 204) return null;
    if (answer.status < 200 || answer.status >= 300) {
      throw Object.assign(
        new HttpError(502, `Garage ${endpoint} answered ${answer.status}`, answer.text.slice(0, 200)),
        { upstream: answer.status },
      );
    }
    try {
      return JSON.parse(answer.text || 'null');
    } catch {
      throw new HttpError(502, `Garage ${endpoint} answered an unreadable body`);
    }
  }

  async garageListKeys() {
    const items = [];
    let offset = null;
    for (;;) {
      const page = await this.garageAdminJson('ListKeysInfo', {
        query: { limit: 500, offset: offset || undefined },
      });
      const rows = Array.isArray(page) ? page : [];
      items.push(...rows);
      if (rows.length < 500) return items;
      offset = rows[rows.length - 1].accessKeyId;
      if (!offset) return items;
    }
  }

  async listParts(bucket, key, uploadId) {
    const objectPath = `/${encodeURIComponent(bucket.name)}/${String(key)
      .split('/')
      .map((part) => encodeURIComponent(part).replace(/[!'()*]/g, (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`))
      .join('/')}`;
    const answer = await this.bufferedRequest({
      method: 'GET',
      path: objectPath,
      query: `uploadId=${encodeURIComponent(uploadId)}`,
      payloadHash: sha256Hex(''),
    });
    if (answer.status === 404) return null;
    if (answer.status !== 200) {
      throw new Error(`the object store answered ${answer.status} listing parts of ${bucket.name}/${key}`);
    }
    const parts = new Map();
    for (const block of answer.body.toString('utf8').matchAll(/<Part>([\s\S]*?)<\/Part>/g)) {
      const number = /<PartNumber>(\d+)<\/PartNumber>/.exec(block[1]);
      const size = /<Size>(\d+)<\/Size>/.exec(block[1]);
      if (number && size) parts.set(Number(number[1]), Number(size[1]));
    }
    return parts;
  }

  async bucketUsage(bucket) {
    let bytes = 0;
    let objects = 0;
    let token = '';
    for (;;) {
      const query = token ? `list-type=2&continuation-token=${encodeURIComponent(token)}` : 'list-type=2';
      const answer = await this.bufferedRequest({
        method: 'GET',
        path: `/${encodeURIComponent(bucket.name)}`,
        query,
        payloadHash: sha256Hex(''),
      });
      if (answer.status === 404) return { bytes: 0, objects: 0 };
      if (answer.status !== 200) {
        throw new Error(`the object store answered ${answer.status} listing ${bucket.name}`);
      }
      const xml = answer.body.toString('utf8');
      for (const block of xml.matchAll(/<Contents>([\s\S]*?)<\/Contents>/g)) {
        const size = /<Size>(\d+)<\/Size>/.exec(block[1]);
        if (size) bytes += Number(size[1]);
        objects += 1;
      }
      if (!/<IsTruncated>\s*true\s*<\/IsTruncated>/.test(xml)) break;
      const next = /<NextContinuationToken>([\s\S]*?)<\/NextContinuationToken>/.exec(xml);
      if (!next || !next[1]) {
        throw new Error(`listing ${bucket.name} was truncated without a continuation token`);
      }
      token = next[1];
    }
    return { bytes, objects };
  }

  async createBucket(name) {
    if (this.backend === 'garage') {
      // Prepare the upstream key before creating the bucket: a failure here must
      // not leave a Garage bucket the gateway has no state for.
      const credentials = await this.ready();
      const answer = await this.garageAdmin('CreateBucket', { body: { globalAlias: name } });
      if (answer.status < 200 || answer.status >= 300) {
        if (answer.status === 409 || /already exists/i.test(answer.text)) {
          throw new HttpError(400, `Bucket already exists: ${name}`);
        }
        throw new HttpError(502, `Garage refused to create ${name}`, answer.text.slice(0, 200));
      }
      const created = JSON.parse(answer.text || '{}');
      const grant = await this.garageAdmin('AllowBucketKey', {
        body: {
          bucketId: created.id,
          accessKeyId: credentials.accessKeyId,
          permissions: { read: true, write: true },
        },
      });
      if (grant.status < 200 || grant.status >= 300) {
        await this.garageAdmin('DeleteBucket', { body: { id: created.id } }).catch(() => {});
        throw new HttpError(502, `Garage refused the gateway grant on ${name}`, grant.text.slice(0, 200));
      }
      return { upstreamId: created.id };
    }
    const credentials = await this.ready();
    const path = `/${encodeURIComponent(name)}`;
    const { response } = await this.sendSigned({
      method: 'PUT',
      path,
      query: '',
      headers: {},
      payloadHash: sha256Hex(''),
      body: Buffer.alloc(0),
    });
    const text = (await readResponse(response)).toString('utf8');
    if (response.statusCode === 409) throw new HttpError(400, `Bucket already exists: ${name}`);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw new HttpError(502, `the object store refused to create ${name}`, text.slice(0, 200));
    }
    return {};
  }

  async deleteBucket(bucket) {
    if (this.backend === 'garage') {
      const answer = await this.garageAdmin('DeleteBucket', { method: 'POST', query: { id: bucket.upstreamId } });
      if (answer.status === 404) return;
      if (answer.status < 200 || answer.status >= 300) {
        if (answer.status === 400 && /not empty|notempty/i.test(answer.text)) {
          throw new HttpError(400, `Bucket not empty: ${bucket.name}`);
        }
        throw new HttpError(502, `Garage refused to delete ${bucket.name}`, answer.text.slice(0, 200));
      }
      return;
    }
    await this.ready();
    const { response } = await this.sendSigned({
      method: 'DELETE',
      path: `/${encodeURIComponent(bucket.name)}`,
      query: '',
      headers: {},
      payloadHash: sha256Hex(''),
      body: Buffer.alloc(0),
    });
    const text = (await readResponse(response)).toString('utf8');
    if (response.statusCode === 404) return;
    if (response.statusCode === 409 || /notempty|not empty/i.test(text)) {
      throw new HttpError(400, `Bucket not empty: ${bucket.name}`);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw new HttpError(502, `the object store refused to delete ${bucket.name}`, text.slice(0, 200));
    }
  }

  signedHeaders({ method, path, query, headers = {}, payloadHash }) {
    const url = endpointUrl(this.endpoint, path, query);
    const signed = signRequest({
      method,
      host: url.host,
      path,
      query,
      headers,
      payloadHash,
      region: this.region,
      accessKeyId: this.credentials.accessKeyId,
      secretAccessKey: this.credentials.secretAccessKey,
    });
    return { url, headers: signed };
  }

  async sendSigned({ method, path, query, headers = {}, payloadHash, body = null, streamIn = null }) {
    await this.ready();
    const signed = this.signedHeaders({ method, path, query, headers, payloadHash });
    const outgoing = { ...headers, ...signed.headers };
    if (body !== null) {
      outgoing['content-length'] = String(body.length);
      return send(signed.url, { method, headers: outgoing, body });
    }
    return send(signed.url, { method, headers: outgoing, streamIn });
  }

  async bufferedRequest({ method, path, query = '', headers = {}, payloadHash, body = null }) {
    const queryText = canonicalQuery(query);
    const { response } = await this.sendSigned({
      method,
      path,
      query: queryText,
      headers,
      payloadHash: payloadHash || sha256Hex(body || ''),
      body,
    });
    const buffer = await readResponse(response);
    return { status: response.statusCode, headers: response.headers, body: buffer };
  }
}

module.exports = { Upstream, endpointUrl, send, readResponse };
