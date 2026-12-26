// The conversion sidecar: runs LibreOffice headless over the files the worker
// places in the shared scratch directory. The pod does not automount the
// service-account token into this container, so an exploit in the converter
// running over member-supplied documents finds no Kubernetes or provider
// credentials to steal.
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { convertFile } = require('./import-convert');

const SHARED_DIR = process.env.CONVERT_SHARED_DIR || path.join(os.tmpdir(), 'import-convert');
const BODY_LIMIT = 16 * 1024;

function insideSharedDir(candidate, dir = SHARED_DIR) {
  const root = path.resolve(dir);
  const resolved = path.resolve(String(candidate || ''));
  return resolved.startsWith(`${root}${path.sep}`);
}

async function handleConvertRequest(body, { convert = convertFile, sharedDir = SHARED_DIR } = {}) {
  const input = String((body && body.input) || '');
  if (!input || !insideSharedDir(input, sharedDir)) {
    return { status: 400, body: { ok: false, error: 'input path is outside the shared scratch directory' } };
  }
  let bytes;
  try {
    bytes = fs.readFileSync(input);
  } catch {
    return { status: 404, body: { ok: false, error: 'input file is gone' } };
  }
  const name = String((body && body.name) || 'file');
  const maxBytes = Number((body && body.maxBytes) || 0);
  const result = await convert(bytes, name, {
    mimeType: String((body && body.mimeType) || ''),
    maxBytes,
    tmpdir: sharedDir,
  });
  if (!result.ok) {
    return { status: 200, body: { ok: false, error: result.error || 'conversion failed' } };
  }
  if (!result.converted) {
    return { status: 200, body: { ok: true, converted: false, name: result.name || name } };
  }
  const output = `${input}.out`;
  fs.writeFileSync(output, result.bytes);
  return {
    status: 200,
    body: {
      ok: true,
      converted: true,
      name: result.name || name,
      mimeType: result.mimeType || '',
      output,
    },
  };
}

function startConverter({ port = Number(process.env.CONVERTER_PORT || 8090) } = {}) {
  const server = http.createServer((req, res) => {
    if (req.method === 'GET' && req.url === '/healthz') {
      res.writeHead(200, { 'content-type': 'text/plain' });
      res.end('ok');
      return;
    }
    if (req.url !== '/convert' || req.method !== 'POST') {
      res.writeHead(404, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ ok: false, error: 'not found' }));
      return;
    }
    const chunks = [];
    let size = 0;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > BODY_LIMIT) {
        res.writeHead(413, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ ok: false, error: 'request too large' }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', async () => {
      let body = null;
      try {
        body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      } catch {
        body = null;
      }
      if (!body) {
        res.writeHead(400, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ ok: false, error: 'bad request' }));
        return;
      }
      try {
        const answer = await handleConvertRequest(body);
        res.writeHead(answer.status, { 'content-type': 'application/json' });
        res.end(JSON.stringify(answer.body));
      } catch (error) {
        res.writeHead(500, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ ok: false, error: String((error && error.message) || error) }));
      }
    });
  });
  server.listen(port);
  return server;
}

if (require.main === module) {
  startConverter();
  console.log(`[import-converter] listening on ${Number(process.env.CONVERTER_PORT || 8090)}`);
}

module.exports = { handleConvertRequest, startConverter, insideSharedDir, SHARED_DIR };
