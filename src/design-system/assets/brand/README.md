# Talos Cloud brand assets

The mark, the lockups and the icons. One drawing serves every theme: colour is
read from the design system's tokens, never baked in.

## Files

| File | What it is | Colour |
| ---- | ---------- | ------ |
| `mark/talos-cloud-mark.svg` | the mark alone — two opposed arcs around a four-point star | `currentColor` |
| `mark/talos-cloud-mark-colour.svg` | the mark, full colour, with its three field dots | tokens |
| `lockup/talos-cloud-logo.svg` | horizontal lockup: mark + `talos-cloud` | one ink |
| `lockup/talos-cloud-logo-colour.svg` | horizontal lockup, mark in colour | tokens |
| `lockup/talos-cloud-logo-stacked.svg` | mark above `talos-cloud` above the tagline | tokens |
| `icon/talos-cloud-icon.svg` | app tile: the mark inverted out of a `primary` plate | tokens |
| `icon/talos-cloud-icon-mono.svg` | the same tile as a one-ink knockout | `currentColor` |
| `icon/favicon.svg` | 16/32 tab icon | baked |
| `icon/apple-touch-icon-180.png`<br>`icon/icon-192.png`<br>`icon/icon-512.png` | raster tiles for iOS and a web manifest | baked |

## Colour

Each SVG declares its own `--talos-cloud-*` properties on its root:

```css
--talos-cloud-ink: var(--foreground, oklch(25% 0.02 255));
```

Inlined in a page, `var(--foreground)` resolves to the live theme, so one file
serves all seven variants in both modes. Used as `<img src>` — where no token can
reach it — the fallback applies, and a `prefers-color-scheme` block swaps the
fallback for the dark one. That is why the media query redefines the properties
instead of the paint.

The tile is the exception in kind, not in mechanism: it inverts into the gated
pair `primary` / `primary-foreground`, because the amber star does not clear
contrast on a primary plate. The star's warm tone lives only where the mark sits
on a page surface.

Favicons and PNGs are baked from Slate light, because an image cannot read a CSS
variable or `currentColor`.

## Proportions

| Part | Value |
| ---- | ----- |
| Lockup mark box | 176 units for a 152 unit wordmark |
| Lockup gap | 36 units (0.24 em of the wordmark) |
| Wordmark | Inter 560, −0.06 em, lowercase |
| Stacked | mark 208, gap 24, wordmark 100, tagline 13 |
| Tile radius | 62 of 272 (the `rounded-lg` proportion) |
| Tile mark | 216 of 272 |

## Rules

- Do not recolour part of the mark. It is one ink, or the primary pair in the tile.
- Do not place the bare mark on `primary`, `accent` or any filled surface — use the tile.
- Do not re-space or re-scale the lockup; the gap is 0.24 em, not "what looks right".
- Do not rotate or mirror the mark, and do not animate it.
- Do not add a plate to the bare mark, or remove the tile from an icon.

## Caveat

The wordmark is `<text>` in Inter. It is correct wherever Inter is loaded — the
sites and the Astro components. A host that renders the lockup without Inter
(Keycloak, Forgejo) needs it converted to paths first.
