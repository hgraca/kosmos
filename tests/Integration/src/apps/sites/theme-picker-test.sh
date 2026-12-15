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

for f in "$PICKER" "$HEADER" "$ICON" "$RUNTIME"; do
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
grep -Fq 'style="background: var(--background)"' "$PICKER" ||
  fail "the trigger swatch must follow the active variant's tokens"
grep -Fq 'style="background: var(--primary)"' "$PICKER" ||
  fail "the trigger swatch dot must follow the active variant's tokens"
grep -Fq 'shadow-raised' "$PICKER" || fail "the panel must use the raised shadow token"
if grep -Fq 'shadow-lg' "$PICKER"; then
  fail "the panel must not use a Tailwind default shadow"
fi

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

echo "      - the picker sits beside the logo, not under it"
if grep -Eq 'flex-col items-start gap-2 sm:w-auto' "$HEADER"; then
  fail "the header still stacks the picker under the logo"
fi
grep -Fq 'class="flex w-full items-center gap-3 sm:w-auto"' "$HEADER" ||
  fail "the header must place the picker beside the logo"
[ "$(grep -c '<ThemePicker />' "$HEADER")" -eq 1 ] ||
  fail "the header renders exactly one picker (the panel id is its own)"

echo "    theme picker is valid"
