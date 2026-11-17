#!/usr/bin/env node
// Generates the token stylesheet from the repository's shared design system.
// The output lives inside the design system, so applications import it in place
// and nothing is copied into an app.

import { execFileSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { findDesignSystem } from './design-system.mjs';

const appRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const designSystem = findDesignSystem(appRoot);

if (!designSystem) {
  console.error(`ERROR: no src/design-system above ${appRoot}`);
  process.exit(1);
}

const out = join(designSystem, 'dist', 'tokens.css');
execFileSync(process.execPath, [join(designSystem, 'build.mjs'), '--out', out], {
  stdio: 'inherit',
});
