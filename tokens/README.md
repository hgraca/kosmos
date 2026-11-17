# Kosmos design tokens

The single source of colour for Kosmos web applications. Nothing else defines a
palette: applications import CSS generated from here and use semantic utilities.

```
tokens/
  kosmos.tokens.json        the contract: meta, typography, radius, spacing
  variants/<variant>.json   one file per variant, light + dark
  build.mjs                 generator and accessibility gate
  dist/                     generated CSS (gitignored)
```

## The contract

`kosmos.tokens.json` holds everything that is the same across variants —
typography, radii, spacing, and the colour space. Every variant must define the
same 26 semantic tokens in both `light` and `dark`:

| Group    | Tokens                                                                          |
| -------- | ------------------------------------------------------------------------------- |
| Surfaces | `background`, `surface`, `surface-raised`                                       |
| Text     | `foreground`, `foreground-muted`                                                |
| Brand    | `primary`, `primary-foreground`, `primary-muted`, `accent`, `accent-foreground` |
| Lines    | `border`, `border-strong`, `input`, `ring`                                      |
| Status   | `success`, `warning`, `danger` (each with `-foreground`)                        |
| Shell    | `sidebar`, `sidebar-foreground`, `sidebar-border`                               |
| Data     | `chart-1`, `chart-2`, `chart-3`                                                 |

Elevation is expressed by the token names, not by lightness: `background` is the
page, `surface` is a band, `surface-raised` is a card. A light theme may make
`surface` slightly darker and `surface-raised` lighter; a dark theme makes both
progressively lighter. Application code never knows the difference.

## Building

```sh
node tokens/build.mjs            # write tokens/dist/
node tokens/build.mjs --check    # validate only
node tokens/build.mjs --out FILE # also write every variant into one file
```

The generator validates the contract — every variant, both modes, all 26 tokens —
and computes WCAG contrast for the pairs that carry text and controls. It exits
non-zero and writes nothing when a pair falls short, so a failing palette cannot
reach an application:

- body and muted text on every surface: **4.5:1**
- primary, success and danger used as text: **4.5:1**
- text on filled primary, accent, success, warning and danger: **4.5:1**
- `border-strong` and `ring` against surfaces: **3:1** (non-text contrast)

## Using it in an application

```css
@import "tailwindcss";
@import "./tokens.generated.css"; /* produced by this generator */

@theme inline {
  --color-background: var(--background);
  --color-foreground: var(--foreground);
  --color-primary: var(--primary);
  /* …one line per token */
}
```

Then use semantic utilities — `bg-background`, `bg-surface`, `text-foreground`,
`text-foreground-muted`, `border-border`, `bg-primary text-primary-foreground`,
`ring-ring`. Raw palette classes (`bg-base-*`, `text-base-content`) are rejected
by the integration test.

The generated CSS keys off two attributes on `<html>`:

| Attribute     | Values                                      |
| ------------- | ------------------------------------------- |
| `data-kosmos` | `slate`, `zinc`, `nord`, `dracula`, `night`, `safe`, `contrast` |
| `data-mode`   | `light` (default), `dark`                   |

With `data-mode` absent, `prefers-color-scheme: dark` selects the dark set.

## Variants

| Variant     | Personality                            | Reach for it when                               |
| ----------- | -------------------------------------- | ----------------------------------------------- |
| **Slate**   | Calm, institutional, dependable        | the general public-facing identity              |
| **Zinc**    | Contemporary, neutral, product-led     | Kosmos should read as a modern software product |
| **Nord**    | Technical, cool, focused               | git hosting, infrastructure, developer tooling  |
| **Dracula** | The original magenta-on-purple palette | comparison only                                 |
| **Night**   | The original navy-and-cyan palette     | comparison only                                 |

**Contrast** carries `highContrast: true`, which raises the generator's floor:
text pairs must reach **7:1** (WCAG AAA) and boundaries 4.5:1, instead of 4.5 and
3. It measures 20.3:1 for body text and 4.85:1 for hairlines in light mode.

**Safe** carries `colorVisionSafe: true`, which makes the generator enforce a
property the other variants do not claim: `success`, `warning` and `danger` must
each be at least 1.5:1 apart *in luminance*, so they stay distinguishable in
greyscale and under red-green colour blindness. For comparison, Nord's `success`
and `danger` sit at 1.05:1 — the same tone to a deuteranope, readable only
because status is always written in words.

Dracula and Night predate this system and were dark-only. Their `dark` set is
faithful to the palette they replaced; their `light` set is derived so the
contract holds and every variant can be compared in both modes.

## Adding a variant

1. Copy a file in `variants/` and change `meta.variant` plus the values.
2. Run `node tokens/build.mjs --check` and fix anything it reports.
3. Import the generated CSS where the variant is offered.

## Removing a variant

Delete its file from `variants/` and regenerate. A variant is independently
installable because each one generates its own CSS file
(`tokens/dist/<variant>.css`); an application that does not want it simply does
not import it, and no other variant is affected.
