#!/usr/bin/env node
// Builds the Talos Cloud design tokens into CSS custom properties, and refuses to
// emit anything that fails WCAG AA.
//
//   node build.mjs                 write dist/{index,<variant>}.css
//   node build.mjs --out <file>    also write every variant into one file
//   node build.mjs --check         validate only, print the worst ratios
//
// One source of truth: the JSON under tokens/. Applications import the CSS it
// generates and never restate a colour.

import { readdir, readFile, mkdir, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const TOKENS_DIR = join(HERE, 'tokens');
const VARIANTS_DIR = join(TOKENS_DIR, 'variants');
const DIST_DIR = join(HERE, 'dist');

/** The semantic contract every variant must satisfy, in both modes. */
const TOKENS = [
  'background',
  'surface',
  'surface-raised',
  'foreground',
  'foreground-muted',
  'primary',
  'primary-foreground',
  'primary-muted',
  'accent',
  'accent-foreground',
  'border',
  'border-strong',
  'input',
  'ring',
  'success',
  'success-foreground',
  'warning',
  'warning-foreground',
  'danger',
  'danger-foreground',
  'sidebar',
  'sidebar-foreground',
  'sidebar-border',
  'chart-1',
  'chart-2',
  'chart-3',
];

/** [foreground, background, kind] — `text` needs AA, `line` needs non-text AA. */
const PAIRS = [
  ['foreground', 'background', 'text'],
  ['foreground', 'surface', 'text'],
  ['foreground', 'surface-raised', 'text'],
  ['foreground-muted', 'background', 'text'],
  ['foreground-muted', 'surface', 'text'],
  ['foreground-muted', 'surface-raised', 'text'],
  ['primary', 'background', 'text'],
  ['primary', 'surface', 'text'],
  ['primary-foreground', 'primary', 'text'],
  ['accent-foreground', 'accent', 'text'],
  ['success', 'background', 'text'],
  ['success-foreground', 'success', 'text'],
  ['warning-foreground', 'warning', 'text'],
  ['danger', 'background', 'text'],
  ['danger-foreground', 'danger', 'text'],
  ['sidebar-foreground', 'sidebar', 'text'],
  // Non-text contrast for boundaries and focus rings.
  ['border-strong', 'background', 'line'],
  ['border-strong', 'surface', 'line'],
  ['ring', 'background', 'line'],
  ['ring', 'surface', 'line'],
];

const fail = (message) => {
  console.error(`ERROR: ${message}`);
  process.exitCode = 1;
};

// --- colour maths -----------------------------------------------------------
// oklch -> linear sRGB -> relative luminance. Gamma is irrelevant to contrast.

function parseOklch(value) {
  const match = /^oklch\(\s*([\d.]+)(%?)\s+([\d.]+)\s+([\d.]+)\s*\)$/.exec(value.trim());
  if (!match) throw new Error(`not an oklch() colour: ${value}`);
  const [, l, pct, c, h] = match;
  return { l: Number(l) / (pct ? 100 : 1), c: Number(c), h: Number(h) };
}

function luminance(value) {
  const { l: L, c: C, h: H } = parseOklch(value);
  const rad = (H * Math.PI) / 180;
  const a = C * Math.cos(rad);
  const b = C * Math.sin(rad);

  const l_ = L + 0.3963377774 * a + 0.2158037573 * b;
  const m_ = L - 0.1055613458 * a - 0.0638541728 * b;
  const s_ = L - 0.0894841775 * a - 1.291485548 * b;
  const l3 = l_ ** 3;
  const m3 = m_ ** 3;
  const s3 = s_ ** 3;

  const r = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3;
  const g = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3;
  const bl = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.707614701 * s3;
  const clamp = (v) => Math.min(1, Math.max(0, v));
  return 0.2126 * clamp(r) + 0.7152 * clamp(g) + 0.0722 * clamp(bl);
}

const contrast = (a, b) => {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
};

// --- CSS generation ---------------------------------------------------------

const indent = (block) => block.split('\n').map((line) => `  ${line}`).join('\n');

function variantCss(variant, mode, base) {
  const selector =
    mode === 'light'
      ? `:root[data-talos-cloud="${variant}"]`
      : `:root[data-talos-cloud="${variant}"][data-mode="dark"]`;
  const decls = TOKENS.map((t) => `--${t}: ${base[t]};`).join('\n');
  return `${selector} {\n${indent(`color-scheme: ${mode};\n${decls}`)}\n}\n`;
}

function systemDarkCss(variant, base) {
  const decls = TOKENS.map((t) => `--${t}: ${base[t]};`).join('\n');
  return `@media (prefers-color-scheme: dark) {
  :root[data-talos-cloud="${variant}"]:not([data-mode="light"]) {
${indent(`color-scheme: dark;\n${decls}`)}
  }
}
`;
}

// A document that names no variant still needs colours: a CMS preview frame, an
// email, an embed. It wears the contract's default variant, and the OS picks the
// mode — the same answer a page gives before anyone chooses.
function defaultVariantCss(name, variant) {
  const light = TOKENS.map((t) => `--${t}: ${variant.light[t]};`).join('\n');
  const dark = TOKENS.map((t) => `--${t}: ${variant.dark[t]};`).join('\n');
  return `/* The default variant, for a document that names none. */
:root {
${indent(`color-scheme: light;\n${light}`)}
}
@media (prefers-color-scheme: dark) {
  :root:not([data-mode="light"]) {
${indent(`color-scheme: dark;\n${dark}`)}
  }
}
`;
}

function sharedCss(tokens) {
  const fonts = Object.entries(tokens.typography.fontFamily)
    .map(([k, v]) => `--font-${k}: ${v};`)
    .join('\n');
  const scale = Object.entries(tokens.typography.scale)
    .map(([k, v]) => `--text-${k}: ${v};`)
    .join('\n');
  const radii = Object.entries(tokens.radius)
    .map(([k, v]) => `--radius-${k}: ${v};`)
    .join('\n');
  const spacing = Object.entries(tokens.spacing)
    .map(([k, v]) => `--spacing-${k}: ${v};`)
    .join('\n');
  const shadows = Object.entries(tokens.shadow ?? {})
    .map(([k, v]) => `--shadow-${k}: ${v};`)
    .join('\n');
  return `:root {\n${indent([fonts, scale, radii, spacing, shadows].filter(Boolean).join('\n'))}\n}\n`;
}

const HEADER = '/* Generated by tokens/build.mjs from tokens/ — do not edit. */\n';

// --- main -------------------------------------------------------------------

const tokens = JSON.parse(await readFile(join(TOKENS_DIR, 'talos-cloud.tokens.json'), 'utf8'));
const files = (await readdir(VARIANTS_DIR)).filter((f) => f.endsWith('.json')).sort();

if (files.length === 0) fail('no variant files under tokens/variants');
if (process.env.DEBUG) console.log(tokens.meta.name);

const variants = [];
const notes = [];
let worst = { ratio: Infinity, where: '' };

for (const file of files) {
  const variant = JSON.parse(await readFile(join(VARIANTS_DIR, file), 'utf8'));
  const name = variant.meta?.variant ?? file.replace(/\.json$/, '');

  for (const mode of ['light', 'dark']) {
    const set = variant[mode];
    if (!set) {
      fail(`${name}: missing "${mode}"`);
      continue;
    }
    const missing = TOKENS.filter((t) => !set[t]);
    if (missing.length) fail(`${name}/${mode}: missing ${missing.join(', ')}`);
    const extra = Object.keys(set).filter((t) => !TOKENS.includes(t));
    if (extra.length) console.warn(`WARN: ${name}/${mode}: unused token(s) ${extra.join(', ')}`);

    // A high-contrast variant promises AAA for text and stronger boundaries.
    const MIN = variant.meta?.highContrast ? 7 : 4.5;
    const MIN_LINE = variant.meta?.highContrast ? 4.5 : 3;

    for (const [fg, bg, kind] of PAIRS) {
      if (!set[fg] || !set[bg]) continue;
      const min = kind === 'line' ? MIN_LINE : MIN;
      let ratio;
      try {
        ratio = contrast(set[fg], set[bg]);
      } catch (error) {
        fail(`${name}/${mode}: ${error.message}`);
        continue;
      }
      if (ratio < worst.ratio) worst = { ratio, where: `${name}/${mode} ${fg} on ${bg}` };
      if (ratio < min) {
        fail(`${name}/${mode}: ${fg} on ${bg} is ${ratio.toFixed(2)}:1, needs ${min}:1`);
      }
    }
  }
  if (variant.meta?.colorVisionSafe) {
    // Colour-vision safety is not only hue: the semantic colours must survive
    // greyscale, so no two of them may sit at the same luminance.
    for (const mode of ['light', 'dark']) {
      const set = variant[mode];
      for (const [a, b] of [['success', 'danger'], ['warning', 'danger'], ['warning', 'success']]) {
        const apart = contrast(set[a], set[b]);
        if (apart < 1.5) {
          fail(
            `${name}/${mode}: ${a} and ${b} are only ${apart.toFixed(2)}:1 apart — indistinguishable in greyscale`,
          );
        }
      }
    }
  } else {
    // Not a failure: these variants are not aimed at colour-vision deficiency and
    // their status is always written, so the label carries the meaning. Say which
    // pairs rely on that, so the gap is visible rather than assumed.
    for (const mode of ['light', 'dark']) {
      const set = variant[mode];
      for (const [a, b] of [['success', 'danger'], ['warning', 'danger'], ['warning', 'success']]) {
        if (!set[a] || !set[b]) continue;
        const apart = contrast(set[a], set[b]);
        if (apart < 1.5) {
          notes.push(
            `${name}/${mode}: ${a} and ${b} are ${apart.toFixed(2)}:1 apart — only the label distinguishes them`,
          );
        }
      }
    }
  }

  variants.push({ name, variant });
}

// The default variant is what an unstyled document wears, so it must exist.
const defaultName = tokens.meta.defaultVariant;
const defaultEntry = variants.find((v) => v.name === defaultName);
if (!defaultEntry) fail(`defaultVariant "${defaultName}" names no variant file`);

if (process.exitCode) {
  console.error('ERROR: token validation failed; nothing written.');
  process.exit(1);
}

const checkOnly = process.argv.includes('--check');
const reportNotes = () => {
  if (!notes.length) return;
  console.log('tokens: status colours that rely on their label alone:');
  for (const note of notes) console.log(`  - ${note}`);
};

if (checkOnly) {
  console.log(`tokens: ${variants.length} variant(s) pass AA`);
  console.log(`tokens: worst pair is ${worst.ratio.toFixed(2)}:1 (${worst.where})`);
  reportNotes();
  process.exit(0);
}

const outAt = process.argv.indexOf('--out');
const outFile = outAt > -1 ? process.argv[outAt + 1] : null;

const combined = [HEADER, sharedCss(tokens)];
combined.push(defaultVariantCss(defaultName, defaultEntry.variant));
for (const { name, variant } of variants) {
  combined.push(variantCss(name, 'light', variant.light));
  combined.push(variantCss(name, 'dark', variant.dark));
  combined.push(systemDarkCss(name, variant.dark));
}

await mkdir(DIST_DIR, { recursive: true });
for (const { name, variant } of variants) {
  const body = [HEADER, sharedCss(tokens), variantCss(name, 'light', variant.light), variantCss(name, 'dark', variant.dark), systemDarkCss(name, variant.dark)];
  await writeFile(join(DIST_DIR, `${name}.css`), body.join('\n'));
}
await writeFile(join(DIST_DIR, 'index.css'), combined.join('\n'));
if (outFile) {
  await mkdir(dirname(outFile), { recursive: true });
  await writeFile(outFile, combined.join('\n'));
}

console.log(
  `tokens: wrote ${variants.length} variant(s), worst pair ${worst.ratio.toFixed(2)}:1 (${worst.where})`,
);
reportNotes();
