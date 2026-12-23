#!/usr/bin/env node
// Exercises the Nextcloud theme reader with fake documents.
//
// The browser script is plain ES5; running it against a fake DOM pins the
// attributes it writes, including the accessibility themes it must preserve.
//
//   node theme-reader-test.mjs <talos-cloud-theme.js>

import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';

const [, , readerFile] = process.argv;
if (!readerFile) {
  console.error('usage: theme-reader-test.mjs <talos-cloud-theme.js>');
  process.exit(1);
}
const code = await readFile(readerFile, 'utf8');

function element(attributes = {}) {
  const map = new Map(Object.entries(attributes));
  return {
    get attributes() {
      return [...map].map(([name, value]) => ({ name, value }));
    },
    setAttribute(name, value) {
      map.set(name, String(value));
    },
    removeAttribute(name) {
      map.delete(name);
    },
    hasAttribute(name) {
      return map.has(name);
    },
    getAttribute(name) {
      return map.has(name) ? map.get(name) : null;
    },
  };
}

function run(cookie, bodyAttributes = { 'data-theme-default': '' }) {
  const document = {
    cookie,
    documentElement: element(),
    body: element(bodyAttributes),
    addEventListener() {},
  };
  vm.runInNewContext(code, { document });
  const body = {};
  for (const attribute of document.body.attributes) {
    body[attribute.name] = attribute.value;
  }
  return {
    root: document.documentElement,
    body,
    attributes: Object.keys(body).filter((name) => name.startsWith('data-theme-')).sort(),
  };
}

let result = run('talos-cloud-theme=slate:light');
assert.equal(result.root.getAttribute('data-talos-cloud'), 'slate');
assert.equal(result.root.getAttribute('data-mode'), 'light');
assert.deepEqual(result.attributes, ['data-theme-light']);
assert.equal(result.body['data-themes'], 'light');

result = run('talos-cloud-theme=nord:dark');
assert.equal(result.root.getAttribute('data-talos-cloud'), 'nord');
assert.equal(result.root.getAttribute('data-mode'), 'dark');
assert.deepEqual(result.attributes, ['data-theme-dark']);
assert.equal(result.body['data-themes'], 'dark');

result = run('talos-cloud-theme=slate:light', {
  'data-theme-light-highcontrast': '',
  'data-theme-opendyslexic': '',
  'data-theme-reduced-motion': '',
  'data-themes': 'light-highcontrast,opendyslexic,reduced-motion',
});
assert.deepEqual(result.attributes, [
  'data-theme-light-highcontrast',
  'data-theme-opendyslexic',
  'data-theme-reduced-motion',
]);
assert.equal(result.body['data-themes'], 'light-highcontrast,opendyslexic,reduced-motion');

result = run('talos-cloud-theme=slate:dark', {
  'data-theme-dark-highcontrast': '',
  'data-theme-reduced-motion': '',
  'data-themes': 'dark-highcontrast,reduced-motion',
});
assert.deepEqual(result.attributes, ['data-theme-dark-highcontrast', 'data-theme-reduced-motion']);
assert.equal(result.body['data-themes'], 'dark-highcontrast,reduced-motion');

console.log('theme reader: accessibility themes preserved');
