#!/usr/bin/env node
// Gates the status text/tint pairs the Nextcloud mapping derives from tokens.
//
// The design-system generator checks token pairs; Nextcloud needs a text colour
// on a tinted status background, so this evaluates those derived pairs with the
// same WCAG calculation for every variant and both modes.
//
//   node theme-contrast.mjs <talos-cloud.css> [generated-rgb.css]

import { readdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';

const [, , cssFile, rgbFile] = process.argv;
if (!cssFile) {
  console.error('usage: theme-contrast.mjs <talos-cloud.css> [generated-rgb.css]');
  process.exit(1);
}

const css = await readFile(cssFile, 'utf8');
const rgbCss = rgbFile ? await readFile(rgbFile, 'utf8') : null;
const variantsDir = 'src/design-system/tokens/variants';
const files = (await readdir(variantsDir)).filter((file) => file.endsWith('.json'));
if (files.length === 0) {
  console.error('theme contrast: no variant files found');
  process.exit(1);
}

const STATUSES = ['error', 'warning', 'success', 'info'];

function declaration(name) {
  const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const match = new RegExp(`${escaped}:\\s*([^;]+);`).exec(css);
  if (!match) {
    console.error(`theme contrast: ${name} is missing from the mapping`);
    process.exit(1);
  }
  return match[1].trim();
}

function mixRule(name) {
  const value = declaration(name);
  const match = /^color-mix\(in srgb, var\((--[a-z-]+)\) (\d+)%, var\(--(surface|foreground)\)\)$/.exec(
    value,
  );
  if (!match) {
    console.error(`theme contrast: ${name} is not an srgb mix over tokens: ${value}`);
    process.exit(1);
  }
  return { token: match[1], percent: Number(match[2]), base: match[3] };
}

const mapped = {};
for (const status of STATUSES) {
  const tint = mixRule(`--color-${status}`);
  const hover = mixRule(`--color-${status}-hover`);
  const text = mixRule(`--color-${status}-text`);
  if (tint.base !== 'surface' || hover.base !== 'surface' || text.base !== 'foreground') {
    console.error(`theme contrast: ${status} mixes do not use surface/foreground as intended`);
    process.exit(1);
  }
  mapped[status] = { tint, hover, text };
}

if (declaration('--color-text-error') !== 'var(--color-error-text)') {
  console.error('theme contrast: --color-text-error must alias --color-error-text');
  process.exit(1);
}
if (declaration('--color-text-success') !== 'var(--color-success-text)') {
  console.error('theme contrast: --color-text-success must alias --color-success-text');
  process.exit(1);
}
for (const status of STATUSES) {
  if (declaration(`--color-${status}-rgb`) !== `var(--talos-cloud-status-${status}-rgb)`) {
    console.error(
      `theme contrast: --color-${status}-rgb must point at the derived tint channels`,
    );
    process.exit(1);
  }
}

function parseOklch(value) {
  const match = /^oklch\(\s*([\d.]+)(%?)\s+([\d.]+)\s+([\d.]+)\s*\)$/.exec(value.trim());
  if (!match) throw new Error(`not an oklch() colour: ${value}`);
  return {
    L: Number(match[1]) / (match[2] ? 100 : 1),
    C: Number(match[3]),
    H: Number(match[4]),
  };
}

function oklchToSrgb(value) {
  const { L, C, H } = parseOklch(value);
  const rad = (H * Math.PI) / 180;
  const a = C * Math.cos(rad);
  const b = C * Math.sin(rad);
  const l_ = L + 0.3963377774 * a + 0.2158037573 * b;
  const m_ = L - 0.1055613458 * a - 0.0638541728 * b;
  const s_ = L - 0.0894841775 * a - 1.291485548 * b;
  const l3 = l_ ** 3;
  const m3 = m_ ** 3;
  const s3 = s_ ** 3;
  const linear = [
    4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
    -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
    -0.0041960863 * l3 - 0.7034186147 * m3 + 1.707614701 * s3,
  ];
  return linear.map((v) => {
    const clamped = Math.min(1, Math.max(0, v));
    return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * clamped ** (1 / 2.4) - 0.055;
  });
}

function luminance(srgb) {
  const linear = srgb.map((v) =>
    v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4,
  );
  return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
}

function contrast(a, b) {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
}

function mixSrgb(a, b, percent) {
  return a.map((value, i) => value * (percent / 100) + b[i] * (1 - percent / 100));
}

function rgbBlock(selector) {
  const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const match = new RegExp(`${escaped}\\s*\\{([^}]*)\\}`).exec(rgbCss);
  if (!match) return null;
  return new Map(
    [...match[1].matchAll(/(--[a-z0-9-]+):\s*([^;]+);/g)].map(([, name, value]) => [
      name,
      value.trim(),
    ]),
  );
}

let worst = { ratio: Infinity, where: '' };
let failures = 0;

for (const file of files) {
  const variant = JSON.parse(await readFile(join(variantsDir, file), 'utf8'));
  const name = variant.meta?.variant ?? file.replace(/\.json$/, '');
  const floor = variant.meta?.highContrast ? 7 : 4.5;

  for (const mode of ['light', 'dark']) {
    const set = variant[mode];
    for (const status of STATUSES) {
      const rule = mapped[status];
      const token = set[rule.tint.token.slice(2)];
      if (!token) {
        console.error(`theme contrast: ${name}/${mode} has no ${rule.tint.token}`);
        process.exit(1);
      }
      const tint = mixSrgb(oklchToSrgb(token), oklchToSrgb(set.surface), rule.tint.percent);
      const hover = mixSrgb(oklchToSrgb(token), oklchToSrgb(set.surface), rule.hover.percent);
      const text = mixSrgb(oklchToSrgb(token), oklchToSrgb(set.foreground), rule.text.percent);
      const backgrounds = [
        ['tint', tint],
        ['hover', hover],
        ['surface', oklchToSrgb(set.surface)],
        ['background', oklchToSrgb(set.background)],
        ['raised', oklchToSrgb(set['surface-raised'])],
      ];
      for (const [label, background] of backgrounds) {
        const ratio = contrast(text, background);
        if (ratio < worst.ratio) {
          worst = { ratio, where: `${name}/${mode} ${status} on ${label}` };
        }
        if (ratio < floor) {
          console.error(
            `theme contrast: ${name}/${mode} ${status} text on ${label} is ${ratio.toFixed(2)}:1, needs ${floor}:1`,
          );
          failures += 1;
        }
      }

      if (rgbCss) {
        const selector =
          mode === 'light'
            ? `:root[data-talos-cloud="${name}"]`
            : `:root[data-talos-cloud="${name}"][data-mode="dark"]`;
        const block = rgbBlock(selector);
        if (!block) {
          console.error(`theme contrast: the generated rgb sheet has no block for ${selector}`);
          process.exit(1);
        }
        const channels = (value) => oklchToSrgb(value).map((v) => Math.round(v * 255));
        const tokenChannels = channels(token);
        const surfaceChannels = channels(set.surface);
        const expected = tokenChannels
          .map((value, index) =>
            Math.round(
              value * (rule.tint.percent / 100) +
                surfaceChannels[index] * (1 - rule.tint.percent / 100),
            ),
          )
          .join(', ');
        const actual = block.get(`--talos-cloud-status-${status}-rgb`);
        if (actual !== expected) {
          console.error(
            `theme contrast: ${name}/${mode} --talos-cloud-status-${status}-rgb is "${actual}", expected "${expected}"`,
          );
          failures += 1;
        }
      }
    }
  }
}

if (failures > 0) {
  process.exit(1);
}

console.log(
  `theme contrast: ${files.length} variant(s) pass, worst ${worst.ratio.toFixed(2)}:1 (${worst.where})`,
);
