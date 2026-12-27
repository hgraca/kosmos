#!/usr/bin/env bash
# A chip shows the active swatch and mode icon; its
# panel's choices carry no visible text.

set -euo pipefail

fail() {
  echo "THEME PICKER TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the theme picker"

DS="src/design-system"
PICKER="$DS/components/molecules/ThemePicker/ThemePicker.astro"
HEADER="$DS/components/molecules/SiteHeader/SiteHeader.astro"
ICON="$DS/components/atoms/Icon/Icon.astro"
RUNTIME="$DS/js/theme.js"
LOGO="$DS/components/atoms/Logo/Logo.astro"

for f in "$PICKER" "$HEADER" "$ICON" "$RUNTIME" "$LOGO"; do
  [ -f "$f" ] || fail "missing $f"
done

# Labels may sit in an attribute, never as text.
renders_label() {
  local stripped="${1//[[:space:]]/}"
  stripped="$(printf '%s' "$stripped" | sed -E 's/[A-Za-z-]+=\{[^}]*\}//g')"
  grep -Eq '\.label\b' <<<"$stripped"
}

echo "      - the trigger discloses the panel, no visible labels"
grep -Fq 'data-theme-trigger' "$PICKER" || fail "the picker needs a trigger"
grep -Fq 'data-theme-panel' "$PICKER" || fail "the picker needs a panel"
grep -Fq 'aria-controls="theme-panel"' "$PICKER" || fail "the trigger must name its panel"
grep -Fq 'id="theme-panel"' "$PICKER" || fail "the panel needs the id the trigger names"
grep -Fq 'aria-expanded="false"' "$PICKER" || fail "the trigger must report expanded state"
if grep -Fq 'aria-haspopup' "$PICKER"; then
  fail "the panel is a group, not a menu — no popup menu"
fi
if renders_label "$(cat "$PICKER")"; then
  fail "the picker must not render labels as visible text"
fi
for sample in '<button aria-label={variant.label}>{ variant.label }</button>' \
  '<span>{cond ? variant.label : ""}</span>' \
  '<span>{variant.label.toUpperCase()}</span>'; do
  if ! renders_label "$sample"; then
    fail "the label guard must catch visible labels: $sample"
  fi
done
if renders_label '<button aria-label={variant.label}></button>'; then
  fail "the label guard must allow an attribute-only label"
fi
grep -Fq 'aria-label={variant.label}' "$PICKER" || fail "variant buttons need a name"
grep -Fq 'aria-label={mode.label}' "$PICKER" || fail "mode buttons need a name"
grep -Fq 'title={variant.label}' "$PICKER" || fail "variant buttons need a tooltip"

echo "      - the script wires open, close and focus both ways"
grep -Fq 'panel.hidden = !open;' "$PICKER" || fail "the panel must toggle hidden"
grep -Fq "trigger.setAttribute('aria-expanded', String(open))" "$PICKER" ||
  fail "the trigger must mirror the panel's open state"
grep -Fq "trigger.addEventListener('click', () => setOpen(panel.hidden))" "$PICKER" ||
  fail "the trigger must toggle the panel"
grep -Fq "if (!(event.target as Element).closest('button[data-variant], button[data-mode]')) return;" "$PICKER" ||
  fail "only a pick may take the close path"
grep -Fq "if (!picker.contains(event.target as Node)) setOpen(false);" "$PICKER" ||
  fail "only a click outside must close the panel"
grep -Fq "if (event.key !== 'Escape' || panel.hidden) return;" "$PICKER" ||
  fail "Escape must close an open panel"
grep -Fq 'const inside = picker.contains(document.activeElement);' "$PICKER" ||
  fail "Escape must record whether focus was inside the picker"
grep -Fq 'if (inside) trigger.focus();' "$PICKER" ||
  fail "Escape must refocus the trigger only from inside"
grep -Eq '^\s*trigger\.focus\(\);$' "$PICKER" || fail "a pick must refocus the trigger"

echo "      - swatches read the variant tokens and are all offered"
for file in "$DS"/tokens/variants/*.json; do
  variant="$(basename "$file" .json)"
  grep -Fq "tokens/variants/$variant.json" "$PICKER" ||
    fail "$variant swatch must read its tokens"
  grep -Fq "id: '$variant'" "$PICKER" || fail "$variant must be offered in the panel"
done
grep -Fq 'rounded-full border border-border-strong' "$PICKER" ||
  fail "variant swatches must be full circles"
grep -Fq 'style="background: var(--primary)"' "$PICKER" ||
  fail "the trigger swatch must follow the active variant's tokens"
grep -Fq 'style={`background: ${variant.light.primary}`}' "$PICKER" ||
  fail "each swatch must fill with its variant colour"
grep -Fq 'shadow-raised' "$PICKER" || fail "the panel must use the raised shadow token"
if grep -Fq 'shadow-lg' "$PICKER"; then
  fail "the panel must not use a Tailwind default shadow"
fi

echo "      - the theme scripts parse as JavaScript"
node --check "$RUNTIME" || fail "the design-system runtime must parse"
astro_script="$(mktemp --suffix=.js)"
trap 'rm -f "$astro_script"' EXIT
awk '/<script is:inline>/{flag=1;next} /<\/script>/{if (flag) exit} flag' \
  src/design-system/components/templates/BaseLayout/BaseLayout.astro > "$astro_script"
node --check "$astro_script" || fail "the layout's pre-paint script must parse"
grep -Fq 'dataset.talosCloud' "$RUNTIME" || fail "the runtime sets the variant through the camel-cased dataset key"
! grep -Eq 'dataset\.talos-cloud' "$RUNTIME" src/design-system/components/templates/BaseLayout/BaseLayout.astro ||
  fail "a hyphenated dataset property is a syntax error"

echo "      - mode icon paints pre-paint, the name comes from theme.js"
grep -Fq ":global(html[data-mode-choice='auto']) [data-mode-icon='auto']," "$PICKER" ||
  fail "auto mode must reveal the auto icon"
grep -Fq ":global(html:not([data-mode-choice='auto'])[data-mode='dark']) [data-mode-icon='dark']," "$PICKER" ||
  fail "dark mode must reveal the dark icon"
grep -Fq ":global(html:not([data-mode-choice='auto']):not([data-mode='dark'])) [data-mode-icon='light'] {" "$PICKER" ||
  fail "light mode must reveal the light icon"
grep -Fq 'display: inline-flex;' "$PICKER" || fail "the active icon must be shown"
grep -Fq "if (!button.dataset.variant && !button.dataset.mode) return;" "$RUNTIME" ||
  fail "the opener must not re-apply the choice (auto would ask for location)"
grep -Fq "const parts = [name('data-variant'), name('data-mode')].filter(Boolean).join(', ');" "$RUNTIME" ||
  fail "theme.js must name the active choice and skip a missing one"
grep -Fq "parts ? \`Design variant and mode: \${parts}\` : 'Design variant and mode'" "$RUNTIME" ||
  fail "theme.js must fall back to the plain trigger name"
for name in sun moon auto; do
  grep -Fq "$name:" "$ICON" || fail "the icon set must draw '$name'"
done

echo "      - the picker sits beside the nav, after the FAQ link"
[ "$(grep -c '<ThemePicker />' "$HEADER")" -eq 1 ] ||
  fail "the header renders exactly one picker (the panel id is its own)"
faq_line="$(awk '/href="\/#faq"/{print NR; exit}' "$HEADER")"
picker_line="$(awk '/<ThemePicker \/>/{print NR; exit}' "$HEADER")"
if [ -z "$faq_line" ] || [ -z "$picker_line" ] || [ "$picker_line" -le "$faq_line" ]; then
  fail "the picker must come after the FAQ link"
fi
nav_block="$(awk '/<nav aria-label="Primary"/{flag=1} flag{print} flag && /<\/nav>/{exit}' "$HEADER")"
[ -n "$nav_block" ] && grep -Fq 'href="/#faq"' <<<"$nav_block" ||
  fail "the primary nav must carry the FAQ link"
if grep -Fq '<ThemePicker />' <<<"$nav_block"; then
  fail "the picker must stay outside the primary nav landmark"
fi
grep -Fq 'class="relative flex max-w-full items-center gap-x-6 pt-0.5"' "$HEADER" ||
  fail "the nav row must cap its width so the nav can wrap"
grep -Fq '<nav aria-label="Primary" class="min-w-0">' "$HEADER" ||
  fail "the nav must be allowed to shrink beside the picker"
row_block="$(awk '/class="relative flex max-w-full items-center gap-x-6 pt-0.5"/{flag=1} flag{print} flag && /<\/nav>/{after=1} after && /<\/div>/{exit}' "$HEADER")"
grep -Fq '<ThemePicker />' <<<"$row_block" ||
  fail "the picker must sit inside the nav row"
logo_block="$(awk '/class="flex w-full items-center sm:w-auto"/{flag=1} flag{print} flag && /<\/div>/{exit}' "$HEADER")"
[ "$(grep -c '[^[:space:]]' <<<"$logo_block")" -eq 3 ] && grep -Fq '<Logo />' <<<"$logo_block" ||
  fail "the logo block holds the logo and nothing else"
[ "$(grep -c 'text-3xl font-semibold' "$LOGO")" -eq 1 ] ||
  fail "the wordmark must be 30px"
grep -Fq '>Talos</a>' "$LOGO" || fail "the wordmark must read Talos"

echo "      - the chip, its icons and its panel stay compact"
grep -Fq 'inline-flex h-6 items-center gap-1 rounded-md' "$PICKER" ||
  fail "the trigger must be 24px tall"
grep -Fq 'const variantOption = `${option} size-5`;' "$PICKER" ||
  fail "variant options must be 20px"
grep -Fq 'const modeOption = `${option} size-5`;' "$PICKER" ||
  fail "mode options must be 20px"
trigger_block="$(awk '/data-theme-trigger/{flag=1} flag{print} flag && /<\/button>/{exit}' "$PICKER")"
[ "$(grep -c '<Icon name={mode.icon} size="size-3.5" />' <<<"$trigger_block")" -eq 1 ] ||
  fail "the trigger icon must be 14px"
mode_block="$(awk '/aria-label="Mode" class="flex gap-1.5"/{flag=1} flag{print} flag && /<\/div>/{exit}' "$PICKER")"
[ "$(grep -c '<Icon name={mode.icon} size="size-3.5" />' <<<"$mode_block")" -eq 1 ] ||
  fail "each mode option must draw its 14px icon"
[ "$(grep -c 'size-2.5 rounded-full border border-border-strong' "$PICKER")" -eq 2 ] ||
  fail "trigger and variant swatches must be 10px circles"
grep -Fq 'absolute right-0 top-full' "$PICKER" || fail "the panel must anchor right"
grep -Fq 'mt-1 flex flex-col gap-1 rounded-md border border-border-strong bg-surface-raised p-1.5' "$PICKER" ||
  fail "the panel must use the compact padding"
grep -Fq 'grid grid-cols-[repeat(4,auto)] gap-1.5' "$PICKER" ||
  fail "variant tracks must size to the buttons, clear of each other"
grep -Fq '<div role="group" aria-label="Mode" class="flex gap-1.5">' "$PICKER" ||
  fail "mode buttons must keep their distance"

echo "    theme picker is valid"
