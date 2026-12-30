#!/usr/bin/env bash
# The console wears the Talos Cloud design system: generated tokens, a mapping
# with no literal colours over every console variable, the shared cookie reader
# plus the console sync, and the brand images.

set -euo pipefail

fail() {
  echo "INBUXA ADMIN THEME TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the inbuxa-admin theme"

APP="src/apps/inbuxa-admin"
CSS="$APP/app/talos-cloud-theme.css"
SYNC="$APP/app/talos-cloud-theme-sync.js"
BUILD="$APP/scripts/build-image.sh"
DOCKERFILE="$APP/Dockerfile"
COOKIE="src/design-system/js/talos-cloud-theme-cookie.js"

for f in "$CSS" "$SYNC" "$BUILD" "$DOCKERFILE" "$COOKIE"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the image carries and links the theme"
grep -Fq 'app/talos-cloud-theme.css' "$DOCKERFILE" || fail "the image must carry the mapping stylesheet"
grep -Fq 'build/talos-cloud-tokens.css' "$DOCKERFILE" || fail "the image must carry the generated tokens"
grep -Fq 'build/talos-cloud-theme.js' "$DOCKERFILE" || fail "the image must carry the cookie reader and sync"
grep -Fq 'talos-cloud-favicon.svg' "$DOCKERFILE" || fail "the image must carry the brand favicon"
grep -Fq 'talos-cloud-apple-touch-icon.png' "$DOCKERFILE" || fail "the image must carry the brand touch icon"
grep -Fq 'assets/inbuxa-mark-IvJ2PEhI.png' "$DOCKERFILE" || fail "the bundled logo mark must be replaced"
grep -Fq 'index.html' "$DOCKERFILE" || fail "the theme must be linked from the static index.html"
grep -Fq "</head>" "$DOCKERFILE" || fail "the build must guard the head injection"
grep -Fq "talos-cloud-theme.js" "$DOCKERFILE" || fail "the reader must be linked from the page"
grep -Fq 'manifest.json' "$DOCKERFILE" || fail "the browser theme colour manifest must be rebranded"
grep -Fq 'favicon.ico' "$DOCKERFILE" || fail "the direct favicon.ico must be replaced too"

echo "      - checking the mapping covers every console variable"
for var in \
  background foreground card card-foreground popover popover-foreground \
  content-background primary primary-foreground secondary secondary-foreground \
  muted muted-foreground accent accent-foreground highlight highlight-soft \
  destructive destructive-foreground border input ring radius \
  chart-1 chart-2 chart-3 chart-4 chart-5; do
  grep -Fq -- "--$var:" "$CSS" || fail "the mapping must declare --$var"
done
for mapping in \
  '--background: var(--tc-background)' \
  '--foreground: var(--tc-foreground)' \
  '--card: var(--tc-surface-raised)' \
  '--content-background: var(--tc-surface)' \
  '--primary: var(--tc-primary)' \
  '--primary-foreground: var(--tc-primary-foreground)' \
  '--muted-foreground: var(--tc-foreground-muted)' \
  '--accent: var(--tc-primary-muted)' \
  '--destructive: var(--tc-danger)' \
  '--border: var(--tc-border)' \
  '--input: var(--tc-input)' \
  '--ring: var(--tc-ring)' \
  '--radius: var(--tc-radius-lg)' \
  '--chart-1: var(--tc-chart-1)'; do
  grep -Fq -- "$mapping" "$CSS" || fail "the mapping must carry '$mapping'"
done
grep -Fq -- '--chart-4: color-mix(' "$CSS" || fail "chart-4 must derive from tokens"
grep -Fq -- '--chart-5: color-mix(' "$CSS" || fail "chart-5 must derive from tokens"
grep -Fq -- '--highlight-soft: color-mix(' "$CSS" || fail "highlight-soft must derive from tokens"
if grep -nE '#[0-9a-fA-F]{3,8}\b|(rgba?|hsla?|oklch|oklab)\([0-9]|:\s*(white|black|red|blue|green)\b' "$CSS"; then
  fail "the mapping must read the tokens, never a literal colour"
fi
if grep -Eq -- '--background:\s*var\(--background\)' "$CSS"; then
  fail "the mapping must not self-reference the console's colliding token names"
fi
grep -Fq ':root[data-talos-cloud]' "$CSS" ||
  fail "the mapping must key on the attribute the cookie reader sets"
grep -Fq ':root.dark' "$CSS" && grep -Fq ':root[data-palette]' "$CSS" ||
  fail "the mapping must outrank the console's own .dark and data-palette blocks"
grep -Fq ':root[data-talos-cloud][data-mode="dark"]' "$CSS" ||
  fail "the mapping must outrank the token sheet's dark-variant selector"
grep -Fq ':root[data-talos-cloud][data-contrast="high"]' "$CSS" &&
  grep -Fq ':root[data-contrast="high"]:not(.dark)' "$CSS" &&
  grep -Fq ':root.dark[data-contrast="high"]' "$CSS" ||
  fail "the console's high-contrast palette must be overridden by the tokens"
grep -Fq 'aria-label="Toggle theme"' "$CSS" ||
  fail "the console's own theme toggle must be neutralised"

echo "      - checking the cookie reader and the console sync"
grep -Fq 'src/design-system/js/talos-cloud-theme-cookie.js' "$BUILD" ||
  fail "build-image.sh must copy the shared cookie reader"
grep -Fq 'talos-cloud-theme-cookie.js' "$BUILD" || fail "the shared reader is the transport"
grep -Fq 'cat "${APP_DIR}/app/talos-cloud-theme-sync.js" >>' "$BUILD" ||
  fail "build-image.sh must append the console sync to the shared reader"
grep -Fq "talos-cloud-theme=" "$COOKIE" || fail "the reader must read the shared cookie"
grep -Fq "setAttribute('data-talos-cloud'" "$COOKIE" || fail "the reader must set data-talos-cloud"
grep -Fq "setAttribute('data-mode'" "$COOKIE" || fail "the reader must set data-mode"
grep -Fq "hasAttribute('data-palette')" "$SYNC" || fail "the sync must clear data-palette"
grep -Fq "removeAttribute('data-palette')" "$SYNC" || fail "the sync must remove data-palette"
grep -Fq "classList.toggle('dark'" "$SYNC" || fail "the sync must mirror the mode onto .dark"
grep -Fq "getAttribute('data-mode')" "$SYNC" || fail "the sync must read data-mode"
grep -Fq 'MutationObserver' "$SYNC" || fail "the sync must survive the console's boot code"

echo "      - checking generated aliases cover every token the mapping reads"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
node src/design-system/build.mjs --out "$tmpdir/tokens.css" >/dev/null ||
  fail "the token sheet must generate"
node "$APP/app/tools/alias-tokens.mjs" "$tmpdir/tokens.css" ||
  fail "the alias generator must run"
grep -Fq -- '--tc-background:' "$tmpdir/tokens.css" ||
  fail "the generated sheet must carry the --tc-* aliases"
while IFS= read -r token; do
  [ -n "$token" ] || continue
  grep -Fq -- "--${token}:" "$tmpdir/tokens.css" ||
    fail "the mapping reads --tc-${token}, which the token sheet does not define"
done <<<"$(grep -oE 'var\(--tc-[a-z0-9-]+\)' "$CSS" | sed -E 's/^var\(--tc-([a-z0-9-]+)\)$/\1/' | sort -u)"

echo "      - checking the sync in a fake document"
cat "$COOKIE" "$SYNC" > "$tmpdir/theme.js"
node tests/Integration/src/apps/inbuxa-admin/theme-sync-test.mjs "$tmpdir/theme.js" ||
  fail "the reader and sync must set the tokens and neutralise the console choice"

echo "      - checking the shared reader is not forked"
grep -Fq "setAttribute('data-talos-cloud'" "$COOKIE" ||
  fail "the platform reader remains the source of the cookie transport"

echo "    - inbuxa-admin theme is valid"
