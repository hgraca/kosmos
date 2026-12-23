#!/usr/bin/env node
// Locates the shared design system from an application directory, so an app can
// import it by one specifier regardless of where it sits in the tree.
//
// The design system lives at <repo>/src/design-system in the Talos Cloud repository
// and at <site-repo>/src/design-system in a seeded site, so walking upwards for
// that relative path finds it in both layouts.

import { existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';

const CANDIDATES = [join('src', 'design-system'), 'design-system'];

export function findDesignSystem(startDir) {
  let dir = resolve(startDir);
  for (;;) {
    for (const candidate of CANDIDATES) {
      const root = join(dir, candidate);
      if (existsSync(join(root, 'tokens', 'talos-cloud.tokens.json'))) return root;
    }
    const parent = dirname(dir);
    if (parent === dir) return null;
    dir = parent;
  }
}
