const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '../../../..');
const BUNDLE_DIGEST = 'b96249532ab219c5a78b57ed4ac05eb92e6446819ac217ced6f81318a0d98e70';
const BUNDLES = [
  'src/apps/sites/platform/public/admin/decap-cms.js',
  'src/apps/sites/template/public/admin/decap-cms.js',
];

function walk(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, out);
    else if (/\.(astro|css|html|js|mjs|ts)$/.test(entry.name)) out.push(full);
  }
  return out;
}

test('no platform, template or design-system page loads an external origin', () => {
  const dirs = [
    'src/design-system/components',
    'src/apps/sites/platform/src',
    'src/apps/sites/template/src',
  ];
  const external = [];
  for (const dir of dirs) {
    for (const file of walk(path.join(ROOT, dir))) {
      const text = fs.readFileSync(file, 'utf8');
      const pattern = /(?:src|href)\s*=\s*["']\s*(https?:\/\/[^"']+)|url\(\s*["']?(https?:\/\/[^"')]+)/gi;
      for (const match of text.matchAll(pattern)) {
        const url = match[1] || match[2] || '';
        let host = '';
        try {
          host = new URL(url).hostname;
        } catch {
          host = '';
        }
        if (host && host !== 'talos-cloud.local' && !host.endsWith('.talos-cloud.local')) {
          external.push(`${path.relative(ROOT, file)}: ${url}`);
        }
      }
    }
  }
  assert.deepEqual(external, [], `external origins found:\n${external.join('\n')}`);
});

test('the CMS admin document loads the vendored Decap bundle locally', () => {
  const admin = path.join(ROOT, 'src/design-system/components/templates/CmsAdmin/CmsAdmin.astro');
  const text = fs.readFileSync(admin, 'utf8');
  assert.match(text, /<script src="\/admin\/decap-cms\.js" is:inline><\/script>/);
  assert.doesNotMatch(text, /unpkg\.com/);
});

test('both site trees vendor the pinned Decap bundle and its licence', () => {
  for (const relative of BUNDLES) {
    const file = path.join(ROOT, relative);
    assert.ok(fs.existsSync(file), `missing ${relative}`);
    const digest = crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
    assert.equal(digest, BUNDLE_DIGEST, `${relative} digest`);
    const licence = `${file}.LICENSE.txt`;
    assert.ok(fs.existsSync(licence), `missing ${path.relative(ROOT, licence)}`);
    assert.ok(fs.readFileSync(licence, 'utf8').length > 0);
  }
});
