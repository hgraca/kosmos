# Kosmos design system

Every reusable design definition for Kosmos web applications lives here, once.
Applications **import it in place** — a token, a colour and the theme layer are
never copied into an app's tree.

```
src/design-system/
  kosmos.tokens.json     the contract: meta, typography, radius, spacing
  variants/<variant>.json  one file per variant, light + dark
  build.mjs              generator and accessibility gate
  theme.css              the application-facing layer (semantic utilities)
  dist/                  generated CSS (gitignored)
```

## What each part owns

| File                 | Owns                                                                                                                                                                                                              |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `kosmos.tokens.json` | everything identical across variants — type scale, radii, spacing, colour space                                                                                                                                   |
| `variants/*.json`    | the 26 semantic tokens, per variant, in `light` and `dark`                                                                                                                                                        |
| `build.mjs`          | validation and CSS generation; refuses to emit a palette that fails its gate                                                                                                                                      |
| `theme.css`          | the mapping from tokens to semantic utilities (`bg-surface`, `text-foreground-muted`, `border-border`), the variables daisyUI components read, and the browser surfaces (selection, caret, scrollbar, focus ring) |

Nothing in `theme.css` names a colour: it reads the custom properties the
generator emits, which is why one stylesheet serves every variant.

## The 26 tokens

| Group    | Tokens                                                                          |
| -------- | ------------------------------------------------------------------------------- |
| Surfaces | `background`, `surface`, `surface-raised`                                       |
| Text     | `foreground`, `foreground-muted`                                                |
| Brand    | `primary`, `primary-foreground`, `primary-muted`, `accent`, `accent-foreground` |
| Lines    | `border`, `border-strong`, `input`, `ring`                                      |
| Status   | `success`, `warning`, `danger` (each with `-foreground`)                        |
| Shell    | `sidebar`, `sidebar-foreground`, `sidebar-border`                               |
| Data     | `chart-1`, `chart-2`, `chart-3`                                                 |

Elevation is expressed by the names, not by lightness: `background` is the page,
`surface` a band, `surface-raised` a card. A light theme may step `surface`
darker and `surface-raised` lighter; a dark theme steps both lighter.

## Building

```sh
node src/design-system/build.mjs            # write dist/
node src/design-system/build.mjs --check    # validate only
node src/design-system/build.mjs --out FILE # also write one combined file
```

The generator validates the contract — every variant, both modes, all 26 tokens
— and computes WCAG contrast for the pairs that carry text and controls. It exits
non-zero and writes nothing when a pair falls short:

- body and muted text on every surface: **4.5:1**
- primary, success and danger used as text: **4.5:1**
- text on filled primary, accent, success, warning and danger: **4.5:1**
- `border-strong` and `ring` against surfaces: **3:1**

Two variants raise those floors through their metadata:

| Flag                    | Effect                                                                                                                                 |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `highContrast: true`    | text pairs must reach **7:1** (AAA), boundaries **4.5:1**                                                                              |
| `colorVisionSafe: true` | `success`, `warning` and `danger` must each be ≥**1.5:1** apart in luminance, so they survive greyscale and red-green colour blindness |

## Consuming it from an application

One alias, two imports. The alias is resolved by walking up for
`src/design-system` (or `design-system`), so the same specifier works in the
Kosmos repository and in a seeded site repository.

```js
// astro.config.mjs (or vite.config.*)
import { findDesignSystem } from "./scripts/design-system.mjs";
const designSystem = findDesignSystem(import.meta.dirname);
export default defineConfig({
  vite: { resolve: { alias: { "@design-system": designSystem } } },
});
```

```css
/* src/styles/app.css */
@import "tailwindcss";
@import "@design-system/dist/tokens.css"; /* generated: one block per variant */
@import "@design-system/theme.css"; /* shared mapping + base layer */
```

Then use semantic utilities only — `bg-background`, `bg-surface`,
`text-foreground`, `text-foreground-muted`, `border-border`,
`bg-primary text-primary-foreground`, `ring-ring`. Raw palette classes
(`bg-base-*`, `text-base-content`) are rejected by the integration test.

The generated CSS keys off two attributes on `<html>`:

| Attribute     | Values                                                          |
| ------------- | --------------------------------------------------------------- |
| `data-kosmos` | `slate`, `zinc`, `nord`, `dracula`, `night`, `safe`, `contrast` |
| `data-mode`   | `light` (default), `dark`                                       |

With `data-mode` absent, `prefers-color-scheme: dark` selects the dark set.

## Variants

| Variant      | Personality                                           | Reach for it when                               |
| ------------ | ----------------------------------------------------- | ----------------------------------------------- |
| **Slate**    | Calm, institutional, dependable                       | the general public-facing identity              |
| **Zinc**     | Contemporary, neutral, product-led                    | Kosmos should read as a modern software product |
| **Nord**     | Technical, cool, focused                              | git hosting, infrastructure, developer tooling  |
| **Safe**     | Okabe–Ito hues, status colours separated by lightness | colour-vision deficiency                        |
| **Contrast** | AAA text, strong boundaries, no subtle tone           | low vision, bright rooms, projectors            |
| **Dracula**  | The original magenta-on-purple palette                | comparison only                                 |
| **Night**    | The original navy-and-cyan palette                    | comparison only                                 |

Dracula and Night predate this system and were dark-only: their `dark` set is
faithful to the palette they replaced, and their `light` set is derived so the
contract holds. They are comparison fodder, not candidates.

Safe and Contrast are the accessibility variants, not stylistic ones. Nord's
`success` and `danger` sit 1.05:1 apart in luminance — the same tone to a
deuteranope — which is exactly what Safe exists to fix.

## Adding a variant

1. Copy a file in `variants/`, change `meta.variant` and the values.
2. Run `node src/design-system/build.mjs --check` and fix anything it reports.
3. Offer it in whichever application exposes a picker.

## Removing a variant

Delete its file and regenerate. Each variant emits its own CSS file
(`dist/<variant>.css`), so an application that does not want one simply does not
offer it; no other variant is affected.

## In a seeded site

The platform site is seeded into its own repository, so `seed_site` copies
`src/design-system` into that repository. The app resolves it there through the
same alias — one specifier, two layouts, no per-app copy of any definition.
