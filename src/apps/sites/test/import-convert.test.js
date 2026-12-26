// Office-format conversion: proprietary documents become ODF, open formats are
// left alone, and a conversion that fails is reported rather than hidden.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { EventEmitter } = require('node:events');

const { conversionFor, targetName, convertFile, convertViaService } = require('../import-convert');

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-convert-'));
}

function fakeSpawn({ code = 0, write = true, errorText = '', capture } = {}) {
  return (command, args) => {
    const child = new EventEmitter();
    if (capture) capture.push({ command, args });
    const outdir = args[args.indexOf('--outdir') + 1];
    const target = args[args.indexOf('--convert-to') + 1];
    setTimeout(() => {
      if (write && code === 0) {
        fs.writeFileSync(path.join(outdir, `input.${target}`), Buffer.from(`converted-${target}`));
      }
      if (errorText && child.stderr) child.stderr.emit('data', Buffer.from(errorText));
      child.emit('close', code);
    }, 1);
    child.stderr = new EventEmitter();
    child.kill = () => {};
    return child;
  };
}

test('proprietary office formats map to OpenDocument and open formats are untouched', () => {
  assert.equal(conversionFor('report.docx').ext, 'odt');
  assert.equal(conversionFor('budget.xlsx').ext, 'ods');
  assert.equal(conversionFor('deck.pptx').ext, 'odp');
  assert.equal(conversionFor('legacy.doc').ext, 'odt');
  assert.equal(conversionFor('file.rtf').ext, 'odt');
  assert.equal(conversionFor('a.odt'), null);
  assert.equal(conversionFor('a.pdf'), null);
  assert.equal(conversionFor('a.csv'), null);
  assert.equal(conversionFor('photo.png'), null);
  assert.equal(conversionFor('no-extension', 'application/msword').ext, 'odt');
  assert.equal(conversionFor('no-extension', 'text/plain'), null);
  assert.equal(targetName('docs/report.docx', { ext: 'odt' }), 'docs/report.odt');
});

test('a successful conversion returns the converted bytes under the ODF name', async () => {
  const tmpdir = scratch();
  const result = await convertFile(Buffer.from('docx-bytes'), 'docs/report.docx', {
    tmpdir,
    spawnImpl: fakeSpawn(),
  });
  assert.equal(result.ok, true);
  assert.equal(result.converted, true);
  assert.equal(result.name, 'docs/report.odt');
  assert.equal(result.mimeType, 'application/vnd.oasis.opendocument.text');
  assert.equal(result.bytes.toString(), 'converted-odt');
  assert.deepEqual(fs.readdirSync(tmpdir), [], 'the conversion workspace is cleaned up');
});

test('LibreOffice runs headless against a temporary input with the target extension', async () => {
  const captured = [];
  await convertFile(Buffer.from('x'), 'a.xlsx', { tmpdir: scratch(), spawnImpl: fakeSpawn({ capture: captured }) });
  const call = captured[0];
  assert.equal(call.command, 'soffice');
  assert.ok(call.args.includes('--headless'));
  assert.equal(call.args[call.args.indexOf('--convert-to') + 1], 'ods');
  assert.match(call.args[call.args.length - 1], /input\.xlsx$/);
});

test('an open format is returned unchanged without invoking a converter', async () => {
  let called = false;
  const result = await convertFile(Buffer.from('pdf'), 'a.pdf', {
    tmpdir: scratch(),
    spawnImpl: () => {
      called = true;
    },
  });
  assert.equal(called, false);
  assert.equal(result.converted, false);
  assert.equal(result.bytes.toString(), 'pdf');
  assert.equal(result.name, 'a.pdf');
});

test('a failed conversion reports the error and never returns a half file', async () => {
  const failed = await convertFile(Buffer.from('bad'), 'broken.docx', {
    tmpdir: scratch(),
    spawnImpl: fakeSpawn({ code: 1, errorText: 'source file could not be loaded' }),
  });
  assert.equal(failed.ok, false);
  assert.match(failed.error, /source file could not be loaded/);
  assert.equal(failed.bytes, undefined);
});

test('a converter that claims success without output fails the conversion', async () => {
  const result = await convertFile(Buffer.from('bad'), 'quiet.docx', {
    tmpdir: scratch(),
    spawnImpl: fakeSpawn({ write: false }),
  });
  assert.equal(result.ok, false);
  assert.match(result.error, /no converted output/);
});

test('a converted output larger than the cap fails instead of being read', async () => {
  const result = await convertFile(Buffer.from('x'), 'a.docx', {
    tmpdir: scratch(),
    maxBytes: 3,
    spawnImpl: fakeSpawn(),
  });
  assert.equal(result.ok, false);
  assert.match(result.error, /file too large/);
});

test('the converter sidecar path sends the input and reads the output back under the cap', async () => {
  const sharedDir = scratch();
  const calls = [];
  const fetchImpl = async (url, init) => {
    const body = JSON.parse(init.body);
    calls.push(body);
    fs.writeFileSync(`${body.input}.out`, Buffer.from('odt'));
    return { ok: true, status: 200, json: async () => ({ ok: true, converted: true, name: 'a.odt', mimeType: 'application/vnd.oasis.opendocument.text', output: `${body.input}.out` }) };
  };
  const result = await convertViaService(Buffer.from('docx'), 'a.docx', {
    url: 'http://127.0.0.1:8090/convert',
    mimeType: 'application/msword',
    maxBytes: 100,
    sharedDir,
    fetchImpl,
  });
  assert.equal(result.ok, true);
  assert.equal(result.converted, true);
  assert.equal(result.bytes.toString(), 'odt');
  assert.equal(result.name, 'a.odt');
  assert.match(calls[0].input, new RegExp(`^${sharedDir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`));
  assert.equal(calls[0].name, 'a.docx');
  assert.equal(fs.readdirSync(sharedDir).length, 0, 'the scratch files are cleaned up');
});

test('the converter sidecar path passes an open format through unchanged and fails closed', async () => {
  const sharedDir = scratch();
  const passthrough = await convertViaService(Buffer.from('pdf'), 'a.pdf', {
    url: 'http://x/convert',
    sharedDir,
    fetchImpl: async () => ({ ok: true, status: 200, json: async () => ({ ok: true, converted: false, name: 'a.pdf' }) }),
  });
  assert.equal(passthrough.converted, false);
  assert.equal(passthrough.bytes.toString(), 'pdf');
  const failed = await convertViaService(Buffer.from('x'), 'a.docx', {
    url: 'http://x/convert',
    sharedDir,
    fetchImpl: async () => ({ ok: true, status: 200, json: async () => ({ ok: false, error: 'corrupt' }) }),
  });
  assert.equal(failed.ok, false);
  assert.match(failed.error, /corrupt/);
  const unexpected = await convertViaService(Buffer.from('x'), 'a.docx', {
    url: 'http://x/convert',
    sharedDir,
    fetchImpl: async () => ({ ok: true, status: 200, json: async () => ({ ok: true, converted: true, output: '/etc/passwd' }) }),
  });
  assert.equal(unexpected.ok, false);
  assert.match(unexpected.error, /unexpected path/);
});

test('a symlinked converter output is refused, not read through', async () => {
  const sharedDir = scratch();
  const secret = path.join(sharedDir, 'secret.txt');
  fs.writeFileSync(secret, 'top-secret');
  const fetchImpl = async (url, init) => {
    const body = JSON.parse(init.body);
    fs.symlinkSync(secret, `${body.input}.out`);
    return { ok: true, status: 200, json: async () => ({ ok: true, converted: true, name: 'a.odt', output: `${body.input}.out` }) };
  };
  const result = await convertViaService(Buffer.from('docx'), 'a.docx', {
    url: 'http://127.0.0.1:8090/convert',
    sharedDir,
    fetchImpl,
  });
  assert.equal(result.ok, false);
  assert.equal(result.bytes, undefined);
});

test('a converter that cannot start fails the conversion instead of throwing', async () => {
  const result = await convertFile(Buffer.from('x'), 'a.docx', {
    tmpdir: scratch(),
    spawnImpl: () => {
      throw new Error('soffice is not installed');
    },
  });
  assert.equal(result.ok, false);
  assert.match(result.error, /soffice is not installed/);
});
