---
name: Talos Cloud
description: European cloud, one account across open-source apps
colors:
  background: "oklch(97.5% 0.008 240)"
  surface: "oklch(94.5% 0.011 240)"
  surface-raised: "oklch(99.5% 0.004 240)"
  foreground: "oklch(28% 0.03 245)"
  foreground-muted: "oklch(46% 0.03 245)"
  primary: "oklch(46% 0.1 245)"
  primary-foreground: "oklch(99% 0.005 240)"
  primary-muted: "oklch(92% 0.02 240)"
  accent: "oklch(52% 0.07 200)"
  accent-foreground: "oklch(99% 0.005 200)"
  border: "oklch(88% 0.012 240)"
  border-strong: "oklch(60% 0.02 240)"
  success: "oklch(48% 0.09 170)"
  warning: "oklch(70% 0.12 80)"
  danger: "oklch(50% 0.16 25)"
  chart-1: "oklch(52% 0.1 245)"
  chart-2: "oklch(58% 0.07 200)"
  chart-3: "oklch(55% 0.08 300)"
typography:
  display:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "2.5rem"
    fontWeight: 600
    lineHeight: 1.05
    letterSpacing: "-0.02em"
  title:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "1.75rem"
    fontWeight: 600
    lineHeight: 1.2
  body:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "1rem"
    fontWeight: 400
    lineHeight: 1.5
  small:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "0.875rem"
    fontWeight: 400
    lineHeight: 1.45
  mock-sm:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "0.45rem"
    fontWeight: 400
    lineHeight: 1.3
  mock:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "0.5rem"
    fontWeight: 400
    lineHeight: 1.3
  mock-lg:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "0.6rem"
    fontWeight: 500
    lineHeight: 1.3
  label:
    fontFamily: "ui-monospace, SFMono-Regular, Menlo, monospace"
    fontSize: "0.75rem"
    fontWeight: 400
    letterSpacing: "0.2em"
rounded:
  sm: "0.375rem"
  md: "0.5rem"
  lg: "0.75rem"
  full: "9999px"
spacing:
  xs: "0.25rem"
  sm: "0.5rem"
  md: "1rem"
  lg: "1.5rem"
  xl: "2.5rem"
components:
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.primary-foreground}"
    rounded: "{rounded.md}"
    padding: "0.625rem 1.25rem"
  button-secondary:
    backgroundColor: "{colors.background}"
    textColor: "{colors.foreground}"
    rounded: "{rounded.md}"
    padding: "0.625rem 1.25rem"
  chip-segment:
    backgroundColor: "{colors.surface-raised}"
    textColor: "{colors.foreground-muted}"
    rounded: "{rounded.sm}"
    padding: "0.375rem"
  chip-segment-selected:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.foreground}"
  card:
    backgroundColor: "{colors.background}"
    textColor: "{colors.foreground}"
    rounded: "{rounded.lg}"
    padding: "1.25rem"
---

# Design System: Talos Cloud

## Overview

**Creative North Star: "The Public Utility"**

Talos Cloud should read like infrastructure a country relies on: calm, accountable,
and unremarkable in the way a good utility is unremarkable. Nothing on the page
shouts for attention; the page earns trust by being orderly, legible and
consistent across every app a person meets. The audience is deciding whether to
move their mail, files and identity here — restraint reads as competence, and
novelty reads as risk.

The system is dense but quiet. Information carries the weight, not decoration:
a comparison table does the arguing that a slogans-and-cards page would fail to
do. Colour is almost entirely structural — a single blue for action, a frost
accent for emphasis inside product mocks, and neutral surfaces that step up in
tone rather than in ornament. The one place the system spends boldness is the
product mock: a miniature application rendered in real markup, at real density,
so the offering looks built rather than promised.

**Key Characteristics:**

- Semantic tokens only; no component restates a colour.
- One action blue, used rarely and consistently.
- Depth from surface tone first, a soft shadow second.
- Type does the hierarchy work: one sans, one mono for data.
- Every variant shares the structure and changes only the token values.

## Colors

A cool, restrained palette built on blue-grey neutrals with a single muted Nordic
blue for action and a frost teal for emphasis inside product surfaces.

### Primary

- **Nordic Blue** (`{colors.primary}`): every primary action, the active step
  number, the emphasised column in the comparison table, and links that act.
  Muted deliberately — it reads as institutional paint, not as a brand shout.
- **Nordic Blue Wash** (`{colors.primary-muted}`): other quiet "this one is
  chosen" fills.

### Secondary

- **Frost Teal** (`{colors.accent}`): used inside product mocks — the identity
  button, the unread marker, the site's publish action. It never appears in the
  page chrome, which is what keeps the mocks reading as other software.

### Neutral

- **Cool Paper** (`{colors.background}`): the page itself.
- **Band** (`{colors.surface}`): alternating section bands, and any card that is
  deliberately quieter than its neighbours.
- **Raised** (`{colors.surface-raised}`): cards, the theme chip and its panel,
  and the window chrome of a product mock.
- **Ink** (`{colors.foreground}`): body text and headings.
- **Muted Ink** (`{colors.foreground-muted}`): secondary text, labels, captions,
  and every status line that is not the primary message.
- **Hairline** (`{colors.border}`) and **Rule** (`{colors.border-strong}`): the
  first separates, the second marks an input boundary or a hover affordance.

### Named Rules

**The One Voice Rule.** The primary blue is used on roughly one element per
screen. Its rarity is what makes it read as a command.

**The Greyscale Rule.** Status colours should stay distinguishable without hue,
and the `safe` variant guarantees it: its `success`, `warning` and `danger` are each
at least 1.5:1 apart in luminance, so a reader with red-green colour blindness still
sees three different weights. The other variants do not promise it — `Contrast`
optimises text contrast instead, and AAA text on a dark ground compresses the range
their luminances can span — so there the written status carries the meaning. The
generator reports which pairs rely on their label rather than hiding the gap.

**The Jurisdiction Rule.** Colour never carries a claim. Status, severity and
state are always written as words; colour only reinforces what the text says.

## Typography

**Display Font:** Inter Variable (with system-ui, sans-serif)
**Body Font:** Inter Variable (same stack)
**Label/Mono Font:** the platform mono stack

**Character:** A neutral grotesque that stays legible at 10px inside a product
mock and holds its shape at 68px in the hero. The mono is reserved for measurement
and machine text — commit shas, section labels — never as decoration.

### Hierarchy

- **Display** (600, clamp 2.25rem–4.25rem, line-height 0.95): the hero headline
  only.
- **Headline** (600, 3xl–4xl, balanced wrapping): section headings; they carry
  their own weight with no decorative preface.
- **Title** (600, base–lg, tight): product and audience card names.
- **Body** (400, lg in the hero, base elsewhere, line-height 1.5): measure capped
  near 70 characters.
- **Label** (400, 0.75rem, 0.2em tracking, uppercase): section labels and status
  lines only.

### Named Rules

**The Mock Scale Rule.** Three steps exist below body — 0.45, 0.5 and 0.6rem —
and only the product mocks may use them. They render a real interface at thumbnail
size, where the body ramp would not fit; nothing else on a page may reach below
`small`.

**The Two Faces Rule.** Sans for everything a person reads; mono for everything a
machine would print. Mono as a mood is not permitted.

## Layout

A 1280px container with 24px gutters, centred, on an eight-step vertical rhythm
(4 / 8 / 16 / 24 / 40). Sections alternate between Cool Paper and Band so the
page reads as a sequence of chapters without needing rules between all of them;
a single hairline marks the boundary where a band ends.

Content sections run full width for the visual blocks (the product grid, the
comparison table) and split 4/8 at large sizes where a heading column beside its
content leaves less dead horizontal space. The sticky bar holds the wordmark on
the left, and the navigation with the theme chip beside it on the right; it is sticky only above
640px, because on a phone it would eat a fifth of the viewport.

Density is deliberate: cards are 20px padded, grids run to four columns on wide
screens, and the table is allowed to scroll horizontally inside its own labelled
region rather than collapse into cards.

## Elevation & Depth

Depth is lifted, in two steps and no more. A band separates one chapter from the
next by tone alone. A card lifts off its band with a one-pixel ring plus a soft
shadow carrying a small vertical offset and a wide blur. The sticky bar casts the
same kind of shadow downward, which is what tells the eye content is passing
underneath it.

### Shadow Vocabulary

- **Raised** (`--shadow-raised`): cards and any surface that must read as sitting
  above the band. Offset 1–4px, blur 2–12px, black at 5–6% alpha.
- **Header** (`--shadow-header`): the sticky bar only.

### Named Rules

**The No Glow Rule.** Shadows have an offset and a blur. A zero-offset coloured
halo is decoration, and this system does not decorate.

## Shapes

Gently curved, never soft or playful: 6px on small controls, 8px on buttons and
inputs, 12px on cards and mock windows. Nothing is fully rounded except dots and
avatars. Borders are one pixel at all times — a hairline for separation, a
stronger rule where a control needs a visible boundary. Form language is
rectangular and steady; no pills for containers, no blobs.

## Components

### Buttons

- **Shape:** gently curved (8px), one-pixel border on secondary only.
- **Primary:** filled with Nordic Blue, text in its paired foreground, 10px × 20px
  padding, 14px medium label.
- **Hover / Focus:** opacity to 90% on hover; a 2px ring in the ring token with a
  3px offset on focus-visible.
- **Secondary:** Raised background, hairline border, ink text; border darkens to
  Rule on hover.

### Chips

- **Style:** the theme picker is a chip — a hairline ring on the Raised surface —
  carrying the active variant's swatch and the active mode's icon, with no visible
  text. It opens a Raised panel of seven swatch buttons and three icon buttons;
  each choice's name lives in `aria-label` and `title`.
- **State:** a pressed choice takes the Band background, ink and the Rule border
  inside the Raised panel; the others stay muted. State is announced with
  `aria-pressed`, not colour or shape alone.

### Cards / Containers

- **Corner Style:** 12px.
- **Background:** Raised on a band; the quieter variant uses Band on a light
  section to recede.
- **Shadow Strategy:** one raised shadow, offset and blurred.
- **Border:** one-pixel hairline.
- **Internal Padding:** 20px, 28px for the larger audience cards.

### Inputs / Fields

- **Style:** Raised background, one-pixel Rule border, 8px radius, 8px × 12px
  padding.
- **Focus:** the shared 2px ring at 3px offset.
- **Error:** text in Danger with the word, not only the colour; the boundary takes
  Danger as well.

### Navigation

Sans wordmark at 30px, semibold, tight tracking. Links are mono, uppercase, 12px,
tracked wide, in Muted Ink; hover brings them to Ink and draws a one-pixel Rule
underneath, reserved in layout so nothing shifts. The bar itself sits on the page colour at 90%
with a backdrop blur and a header shadow, sticky above 640px.

### Audience figure

The two audience cards answer "who is this for", so they show people rather than a
product surface: one bust for a single account, three for a group. They are filled
silhouettes rather than outlines — a solid head and shoulders over a soft body,
with the group's outer figures stepped back in tone so the centre one is the
subject. No illustration, no photography, and nothing else on the page is
figurative.

### Product mock

The signature component: a miniature application built from real markup rather
than an illustration — window chrome with a URL, then the actual structure of the
product it stands for (an inbox with senders and subjects, a repository with
branches and commit shas, a file table, a sign-in form). It is decorative to
assistive technology and inherits the current variant's tokens, which is how one
mock serves five palettes.

## Do's and Don'ts

### Do:

- **Do** reach for a semantic utility (`bg-surface`, `text-foreground-muted`,
  `border-border`) before writing a colour by hand.
- **Do** keep body text at or above 4.5:1 and boundaries at or above 3:1 in both
  modes — the token gate enforces it before CSS is written.
- **Do** let a band, a hairline and one shadow do the separation before adding a
  border.
- **Do** state status in words; colour reinforces, never decides.
- **Do** keep the mono for data: shas, sizes, labels, measurements.

### Don't:

- **Don't** add a second accent colour to the page chrome; Frost Teal belongs to
  the mocks.
- **Don't** use a shadow without an offset — that is a glow, and glows are not in
  this system.
- **Don't** fully round a container, or mix radii within one component.
- **Don't** hardcode a hex, rgb or oklch value in application code; the tokens are
  the only source.
- **Don't** put a price, a customer count or a testimonial anywhere until the
  product has one to defend.
