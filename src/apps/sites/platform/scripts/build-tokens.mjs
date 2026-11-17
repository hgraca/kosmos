#!/usr/bin/env node
// Generates the stylesheet this app imports, from the repository's single token
// source. It walks up to find tokens/, so the same script works in this checkout
// and in the site's own repository after seeding.

import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const appRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');

let dir = appRoot;
let tokensDir = null;
while (!tokensDir) {
  if (existsSync(join(dir, 'tokens', 'kosmos.tokens.json'))) {
    tokensDir = join(dir, 'tokens');
    break;
  }
  const parent = dirname(dir);
  if (parent === dir) break;
  dir = parent;
}

if (!tokensDir) {
  console.error(`ERROR: no tokens/kosmos.tokens.json above ${appRoot}`);
  process.exit(1);
}

const out = join(appRoot, 'src', 'styles', 'tokens.generated.css');
execFileSync(process.execPath, [join(tokensDir, 'build.mjs'), '--out', out], {
  stdio: 'inherit',
});
