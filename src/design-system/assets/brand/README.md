# Talos Cloud brand assets

The mark, the lockups and the icons. One drawing serves every theme: the ink roles
read the design system's tokens, never a baked colour. The emblem is a shield of
twelve stars on a blue plate, with circuit traces behind it.

## Files

| File                                                                          | What it is                                                | Colour              |
| ----------------------------------------------------------------------------- | --------------------------------------------------------- | ------------------- |
| `mark/talos-cloud-mark.svg`                                                   | the emblem alone, cropped to its ink                      | `currentColor`      |
| `mark/talos-cloud-mark-colour.svg`                                            | the emblem on its blue plate                              | plate               |
| `lockup/talos-cloud-logo.svg`                                                 | horizontal lockup: emblem + `talos-cloud`                 | one ink             |
| `lockup/talos-cloud-logo-colour.svg`                                          | horizontal lockup, emblem on the plate                    | plate + ink         |
| `lockup/talos-cloud-logo-stacked.svg`                                         | emblem on the plate above `talos-cloud` above the tagline | plate + ink + muted |
| `icon/talos-cloud-icon.svg`                                                   | app tile: the emblem on the plate, rounded                | plate               |
| `icon/talos-cloud-icon-mono.svg`                                              | the same tile as a one-ink knockout                       | `currentColor`      |
| `icon/favicon.svg`                                                            | 16/32 tab icon — the shield alone, without the traces     | baked               |
| `icon/apple-touch-icon-180.png`<br>`icon/icon-192.png`<br>`icon/icon-512.png` | raster tiles for iOS and a web manifest                   | baked               |

## Colour

Each SVG declares its own `--talos-cloud-*` properties on its root:

```css
--talos-cloud-ink: var(--foreground, oklch(25% 0.02 255));
--talos-cloud-plate-from: #012b93;
--talos-cloud-plate-to: #001e68;
```

Inlined in a page, `var(--foreground)` resolves to the live theme, so one file
serves all seven variants in both modes. Used as `<img src>` — where no token can
reach it — the fallback applies, and a `prefers-color-scheme` block swaps the
fallback for the dark one. That is why the media query redefines the properties
instead of the paint.

The plate is the exception: its two blues are brand-fixed (`--talos-cloud-plate-*`,
the same in light and dark) and the emblem on it is always white. The plate's
glow is the SVG gradient the logo was drawn with — flat to 68% of the radius,
ramping to the edge colour by 88%.

Favicons and PNGs are baked from the plate, because an image cannot read a CSS
variable or `currentColor`.

## Proportions

| Part            | Value                                                       |
| --------------- | ----------------------------------------------------------- |
| Emblem ink box  | 567 × 569 of the 1024 canvas                                |
| Plate crop      | the emblem box with a 12% margin, squared (706)             |
| Mark box        | 120 units; the emblem's ink fills it                        |
| Lockup mark box | 176 units for a 152 unit wordmark                           |
| Lockup gap      | 36 units (0.24 em of the wordmark)                          |
| Wordmark        | Inter 560, −0.06 em, lowercase                              |
| Stacked         | plate 208, gap 24, wordmark 100, tagline 13                 |
| Tile radius     | 62 of 272 (the `rounded-lg` proportion)                     |
| Favicon         | 32 units; the shield's own box with a 12% margin, no traces |

The mark's whole ink — shield, stars and the circuit traces — sets the 120 unit
box, so the shield itself is a little over half of it.

## Rules

- Do not recolour the plate. Its blues and the white emblem are one drawing.
- Do not place `mark-colour`, `icon` or any plate version on `primary`, `accent` or
  any filled surface — use `mark` (one ink) there.
- Do not re-space or re-scale the lockup; the gap is 0.24 em, not "what looks right".
- Do not rotate or mirror the mark, and do not animate it.
- Do not add a plate to the bare mark, or remove the tile from an icon.
- Do not put the circuit traces in the favicon; they are mush at 16 px.

## Caveat

The wordmark is `<text>` in Inter. It is correct wherever Inter is loaded — the
sites and the Astro components. A host that renders the lockup without Inter
(Keycloak, Forgejo) needs it converted to paths first.

The emblem was traced from a raster logo. Its circuit traces are fine at lockup
and tile size and can read as broken strokes below 64 px — which is why the
favicon carries the shield alone.
