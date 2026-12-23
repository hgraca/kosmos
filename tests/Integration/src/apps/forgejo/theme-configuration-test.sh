#!/usr/bin/env bash
# The forge's look is the Talos Cloud design system's, not Forgejo's. The variant and
# the mode come from the choice the site already mirrored into the shared
# `talos-cloud-theme` cookie; the palette comes from the generated tokens, and this
# app's stylesheet only maps Forgejo's variable names onto them. These checks
# lock the wiring that keeps those three pieces together.

set -euo pipefail

fail() {
  echo "FORGEJO THEME TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the forgejo theme"

THEME="src/apps/forgejo/theme"
HEADER="$THEME/header.tmpl"
MAPPING="$THEME/talos-cloud.css"
SCRIPT="src/apps/forgejo/scripts/set-config.sh"
CONFIG="src/apps/forgejo/config/app.ini.template"
VARIANTS="src/design-system/tokens/variants"

for f in "$HEADER" "$MAPPING" "$SCRIPT" "$CONFIG"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the hook lands after Forgejo's own stylesheets"
grep -Fq 'talos-cloud-tokens.css' "$HEADER" || fail "the header hook must link the generated tokens"
grep -Fq 'talos-cloud.css' "$HEADER" || fail "the header hook must link the mapping"
grep -Fq 'data-talos-cloud' "$HEADER" || fail "the hook must set data-talos-cloud before paint"
grep -Fq 'data-mode' "$HEADER" || fail "the hook must set data-mode before paint"

echo "      - checking the choice arrives on the same transport the site writes"
grep -Fq 'talos-cloud-theme' "$HEADER" || fail "the hook must read the talos-cloud-theme cookie"
grep -Fq "document.cookie" "$HEADER" || fail "the cookie is the only way the choice crosses origins"
grep -Fq 'prefers-color-scheme' "$HEADER" || fail "a visit without a cookie must follow the operating system"

echo "      - checking every variant the design system ships is accepted"
for path in "$VARIANTS"/*.json; do
  name="$(basename "$path" .json)"
  grep -Fq "'$name'" "$HEADER" || fail "the hook must accept the '$name' variant"
done

echo "      - checking the palette is mapped, never restated"
for pair in \
  '--color-body: var(--background)' \
  '--color-box-body: var(--surface)' \
  '--color-box-header: var(--surface-raised)' \
  '--color-text: var(--foreground)' \
  '--color-text-light: var(--foreground-muted)' \
  '--color-primary: var(--primary)' \
  '--color-primary-contrast: var(--primary-foreground)' \
  '--color-secondary: var(--border)' \
  '--color-input-border: var(--border-strong)' \
  '--color-red: var(--danger)' \
  '--color-green: var(--success)'; do
  grep -Fq -- "$pair" "$MAPPING" || fail "the mapping must contain '$pair'"
done
# The warning tone is dark enough to be read where Forgejo uses it as text.
grep -Eq -- '--color-yellow: color-mix\(.*var\(--warning\)' "$MAPPING" ||
  fail "the warning tone must be derived from the token so it can carry text"
if grep -Eq '#[0-9a-fA-F]{3,8}([^0-9a-fA-F]|$)' "$MAPPING"; then
  fail "the mapping must not restate a colour: the tokens are the palette"
fi
grep -Fq -- 'color-mix(' "$MAPPING" || fail "the derived shades must come from the tokens"

echo "      - checking the generated stylesheet is built, not committed"
[ ! -e "$THEME/tokens.css" ] || fail "the tokens must be generated at apply time, not committed"
grep -Fq 'build.mjs --out' "$SCRIPT" || fail "set-config.sh must generate the tokens from the design system"
grep -Fq 'forgejo-theme' "$SCRIPT" || fail "set-config.sh must publish the theme ConfigMap"
for key in header.tmpl talos-cloud-tokens.css talos-cloud.css; do
  grep -Fq -- "--from-file=$key" "$SCRIPT" || fail "the theme ConfigMap must carry $key"
done

echo "      - checking Forgejo's own theme picker is not offered"
grep -Fq 'THEMES = forgejo-auto' "$CONFIG" || fail "only the theme the hook is written against may be offered"
grep -Fq 'DEFAULT_THEME = forgejo-auto' "$CONFIG" || fail "the default theme must be the one the hook is written against"

echo "    - forgejo theme is valid"
