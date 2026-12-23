# Talos Cloud design system

Every reusable design definition for Talos Cloud web applications lives here, once.
Applications **import it in place** — a token, a colour, a component — through one
`@design-system` alias. Nothing is copied into an app's own tree.

```
src/design-system/
  tokens/
    talos-cloud.tokens.json     the contract: meta, typography, radius, spacing
    variants/<variant>.json  one file per variant, light + dark
  css/
    theme.css              the application-facing layer (semantic utilities)
  components/
    atoms/<Name>/          single-purpose, no composition
    molecules/<Name>/      a small group of atoms working as one unit
  build.mjs                generator and accessibility gate
  dist/                    generated CSS (gitignored)
```

## The tiers

The components follow atomic design, and are placed at the **lowest tier that
fits**. Composition runs downward only: a molecule may import an atom, never the
reverse. Each component owns a directory with its markup and a barrel:

| Tier     | Component              | Why that tier                                                 |
| -------- | ---------------------- | ------------------------------------------------------------- |
| atom     | `MockIcon`             | one drawn icon, no composition                                |
| atom     | `AudienceMock`         | a single self-contained figure                                |
| molecule | `AppWindow`            | composes `MockIcon` with window chrome and a product layout   |
| molecule | `ThemePicker`          | a chip that opens a panel of variant swatches and mode icons  |
| molecule | `ConfirmDialog`        | a modal confirmation with an optional typed phrase            |
| template | `BaseLayoutWithHeader` | the portal's document shell with its one header               |
| template | `CmsAdmin`             | the document every site's `/admin/` serves, minus its preview |

Page-level composition stays in the application — `src/pages/index.astro` is the
page tier — and a document shell belongs to the system whenever every application
should wear it unchanged: the portal's layout, and the editor every site opens at
`/admin/`. What encodes one site's content or its preview does not belong. The
system holds what another Talos Cloud application would want unchanged.

Component tests and stories are not colocated yet: there is no component test
harness here, and the system's own guarantees are enforced by `build.mjs` and the
token test instead. Add them when a harness exists rather than shipping empty
files.

## What each part owns

| Path                        | Owns                                                                                                                                                                                                              |
| --------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `tokens/talos-cloud.tokens.json` | everything identical across variants — type scale, radii, spacing, shadows, colour space — and which variant a document wears when it names none                                                                  |
| `tokens/variants/*.json`    | the 26 semantic tokens, per variant, in `light` and `dark`                                                                                                                                                        |
| `build.mjs`                 | validation and CSS generation; refuses to emit a palette that fails its gate                                                                                                                                      |
| `css/theme.css`             | the mapping from tokens to semantic utilities (`bg-surface`, `text-foreground-muted`, `border-border`), the variables daisyUI components read, and the browser surfaces (selection, caret, scrollbar, focus ring) |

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

One alias, then import whatever you need. The alias is resolved by walking up for
`src/design-system` (or `design-system`), so the same specifiers work in the
Talos Cloud repository and in a seeded site repository.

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
@import "@design-system/dist/tokens.css"; /* generated: the default, then one block per variant */
@import "@design-system/css/theme.css"; /* shared mapping + base layer */
```

```astro
---
import { AppWindow } from '@design-system/components/molecules/AppWindow';
import { AudienceMock } from '@design-system/components/atoms/AudienceMock';
---
```

Use semantic utilities only — `bg-background`, `bg-surface`, `text-foreground`,
`text-foreground-muted`, `border-border`, `bg-primary text-primary-foreground`,
`ring-ring`. Raw palette classes (`bg-base-*`, `text-base-content`) are rejected
by the integration test.

The generated CSS keys off two attributes on `<html>`:

| Attribute     | Values                                                          |
| ------------- | --------------------------------------------------------------- |
| `data-talos-cloud` | `slate`, `zinc`, `nord`, `dracula`, `night`, `safe`, `contrast` |
| `data-mode`   | `light` (default), `dark`                                       |

With `data-mode` absent, `prefers-color-scheme: dark` selects the dark set.

A document that names no variant still gets colours: the contract's
`meta.defaultVariant` (Slate) is also emitted on a plain `:root`, with
`prefers-color-scheme` choosing the mode. That is what carries the design into a
surface that has no root of ours to attribute — a CMS preview frame, an email, an
embed — and `data-talos-cloud` still overrides it wherever a choice exists. The
Keycloak and Forgejo themes are handed the same artefact and ignore the block for
that reason: both set `data-talos-cloud` before paint.

### Sharing the choice across hosts

The choice is saved in localStorage, which is scoped to one origin, so the
runtime also mirrors it into a `talos-cloud-theme=<variant>:<mode>` cookie on the
shared parent domain. Applications that answer on their own hostname read it
back and set the same two attributes before the first paint — the Keycloak login
and account themes, Forgejo and every seeded site each do, with a small inline
script. An `auto` choice is written as the mode it resolved to, because only the
origin that asked for the visitor's place can resolve it.

## Variants

| Variant      | Personality                                           | Reach for it when                               |
| ------------ | ----------------------------------------------------- | ----------------------------------------------- |
| **Slate**    | Calm, institutional, dependable                       | the general public-facing identity              |
| **Zinc**     | Contemporary, neutral, product-led                    | Talos Cloud should read as a modern software product |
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

1. Copy a file in `tokens/variants/`, change `meta.variant` and the values.
2. Run `node src/design-system/build.mjs --check` and fix anything it reports.
3. Offer it in whichever application exposes a picker.

## Adding a component

Put it at the lowest tier that fits, in its own directory with a barrel:

```
components/atoms/StatusDot/
  StatusDot.astro
  index.ts          export { default as StatusDot } from './StatusDot.astro';
```

A molecule importing an atom is the intended direction; the reverse is a review
catch, because the compiler will not stop it.

## Removing a variant

Delete its file and regenerate. Each variant emits its own CSS file
(`dist/<variant>.css`), so an application that does not want one simply does not
offer it; no other variant is affected.

## In a seeded site

The platform site, every user site and every organisation site are seeded into
their own repositories, so `seed_site` copies `src/design-system` into each. The
app resolves it there through the same alias. The copy is frozen at seed time —
a site is written once and then left to its owner — so a design-system change
reaches a seeded site only when it is re-seeded or republished.
