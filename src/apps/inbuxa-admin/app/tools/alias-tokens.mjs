#!/usr/bin/env node
// Adds --tc-* aliases beside each generated token declaration.
//
// The console uses the same custom-property names as the design system
// (--background, --foreground, --primary, ...), so a mapping that repointed
// them at themselves would be a CSS cycle. The aliases carry the raw values
// under a prefix the mapping can read.
//
//   node alias-tokens.mjs <tokens.css>

import { readFile, writeFile } from 'node:fs/promises';

const [, , file] = process.argv;
if (!file) {
  console.error('ERROR: usage: alias-tokens.mjs <tokens.css>');
  process.exit(2);
}

const source = await readFile(file, 'utf8');
const out = [];
for (const line of source.split('\n')) {
  out.push(line);
  const match = /^(\s*)--([a-z0-9-]+):\s*(.+);\s*$/.exec(line);
  if (match) {
    out.push(`${match[1]}--tc-${match[2]}: ${match[3]};`);
  }
}
await writeFile(file, `${out.join('\n')}`);
