// The conversion sidecar: it converts only files inside its shared scratch
// directory and reports the output path for the worker to read back.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { handleConvertRequest, insideSharedDir } = require('../import-converter');

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-converter-'));
}

test('a path outside the shared scratch directory is refused', async () => {
  const shared = scratch();
  assert.equal(insideSharedDir('/etc/passwd', shared), false);
  const answer = await handleConvertRequest({ input: '/etc/passwd', name: 'passwd' }, { sharedDir: shared });
  assert.equal(answer.status, 400);
  assert.equal(insideSharedDir(path.join(shared, 'x.docx'), shared), true);
});

test('a missing input file is reported, not thrown', async () => {
  const shared = scratch();
  const answer = await handleConvertRequest(
    { input: path.join(shared, 'gone.docx'), name: 'gone.docx' },
    { sharedDir: shared },
  );
  assert.equal(answer.status, 404);
});

test('a converted result is written to the shared output path', async () => {
  const shared = scratch();
  const input = path.join(shared, 'in.docx');
  fs.writeFileSync(input, 'docx');
  const answer = await handleConvertRequest(
    { input, name: 'a.docx', mimeType: 'application/msword', maxBytes: 100 },
    {
      sharedDir: shared,
      convert: async (bytes, name, options) => ({
        ok: true,
        converted: true,
        bytes: Buffer.from('odt'),
        name: 'a.odt',
        mimeType: 'application/vnd.oasis.opendocument.text',
      }),
    },
  );
  assert.equal(answer.status, 200);
  assert.equal(answer.body.ok, true);
  assert.equal(answer.body.converted, true);
  assert.equal(answer.body.output, `${input}.out`);
  assert.equal(fs.readFileSync(`${input}.out`, 'utf8'), 'odt');
});

test('a passthrough or a failed conversion is reported without output', async () => {
  const shared = scratch();
  const input = path.join(shared, 'in.pdf');
  fs.writeFileSync(input, 'pdf');
  const passthrough = await handleConvertRequest(
    { input, name: 'a.pdf' },
    { sharedDir: shared, convert: async () => ({ ok: true, converted: false, bytes: Buffer.from('pdf'), name: 'a.pdf' }) },
  );
  assert.equal(passthrough.body.converted, false);
  const failed = await handleConvertRequest(
    { input, name: 'a.docx' },
    { sharedDir: shared, convert: async () => ({ ok: false, error: 'corrupt document' }) },
  );
  assert.equal(failed.body.ok, false);
  assert.match(failed.body.error, /corrupt/);
  assert.ok(!fs.existsSync(`${input}.out`));
});
