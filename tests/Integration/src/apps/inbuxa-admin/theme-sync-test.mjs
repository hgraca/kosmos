#!/usr/bin/env node
// Exercises the shared cookie reader plus the console sync against a fake DOM.
//
//   node theme-sync-test.mjs <talos-cloud-theme.js>

import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';

const [, , file] = process.argv;
if (!file) {
  console.error('ERROR: usage: theme-sync-test.mjs <talos-cloud-theme.js>');
  process.exit(2);
}
const code = await readFile(file, 'utf8');

function element(attributes = {}) {
  const map = new Map(Object.entries(attributes));
  const classes = new Set();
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
    classList: {
      contains: (name) => classes.has(name),
      toggle(name, force) {
        if (force === undefined) {
          if (classes.has(name)) classes.delete(name);
          else classes.add(name);
        } else if (force) {
          classes.add(name);
        } else {
          classes.delete(name);
        }
        return classes.has(name);
      },
      remove: (name) => classes.delete(name),
    },
  };
}

function run(cookie, setup, trigger) {
  const root = element();
  const body = element();
  let observe = null;
  let callback = null;
  const document = {
    cookie,
    documentElement: root,
    body,
    addEventListener() {},
  };
  const MutationObserver = class {
    constructor(fn) {
      callback = fn;
    }
    observe(target, options) {
      observe = { target, options };
    }
  };
  vm.runInNewContext(code, { document, MutationObserver });
  if (setup) setup(root, document);
  if (trigger) {
    if (!observe || observe.target !== root || callback === null) {
      throw new Error('the sync must observe the root attributes');
    }
    callback();
  }
  return root;
}

let root = run('talos-cloud-theme=nord:dark');
assert.equal(root.getAttribute('data-talos-cloud'), 'nord');
assert.equal(root.getAttribute('data-mode'), 'dark');
assert.equal(root.getAttribute('data-palette'), null);
assert.equal(root.classList.contains('dark'), true);

root = run('talos-cloud-theme=slate:light', (el) => {
  el.setAttribute('data-palette', 'dracula');
  el.classList.toggle('dark', true);
}, true);
assert.equal(root.getAttribute('data-talos-cloud'), 'slate');
assert.equal(root.getAttribute('data-mode'), 'light');
assert.equal(root.getAttribute('data-palette'), null);
assert.equal(root.classList.contains('dark'), false);

root = run('talos-cloud-theme=zinc:dark', (el) => {
  el.setAttribute('data-palette', 'default');
  el.setAttribute('data-contrast', 'high');
  el.classList.toggle('dark', false);
}, true);
assert.equal(root.getAttribute('data-palette'), null);
assert.equal(root.getAttribute('data-contrast'), 'high');
assert.equal(root.classList.contains('dark'), true);

console.log('theme sync: console palette and theme choice neutralised');
