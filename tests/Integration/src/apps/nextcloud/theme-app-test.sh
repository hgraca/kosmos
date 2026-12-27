#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD THEME TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the talos_cloud_theme app"

APP="src/apps/nextcloud/app/talos_cloud_theme"
INFO="$APP/appinfo/info.xml"
BOOT="$APP/lib/AppInfo/Application.php"
CSS="$APP/css/talos-cloud.css"
JS="src/design-system/js/talos-cloud-theme-cookie.js"
SEED="src/apps/nextcloud/scripts/seed.sh"

for file in "$INFO" "$BOOT" "$CSS" "$JS" "$SEED"; do
  [ -f "$file" ] || fail "missing $file"
done
grep -Fq 'src/design-system/js/talos-cloud-theme-cookie.js' src/apps/nextcloud/scripts/build-image.sh ||
  fail "the shared cookie reader must be copied into the app by build-image.sh"
grep -Fq '${APP_DIR}/talos_cloud_theme/js/talos-cloud-theme.js' src/apps/nextcloud/scripts/build-image.sh ||
  fail "the reader must land at the path the app registers"

echo "      - checking the app declares itself to Nextcloud"
grep -Fq '<id>talos_cloud_theme</id>' "$INFO" || fail "the app id must match its directory"
grep -Fq '<namespace>TalosCloudTheme</namespace>' "$INFO" || fail "the namespace roots the boot class"
grep -Eq '<nextcloud min-version="3[0-9]"' "$INFO" || fail "the app must declare the versions it runs on"

echo "      - checking the boot class adds the sheet, the triplets, the mapping and the reader"
grep -Fq 'implements IBootstrap' "$BOOT" || fail "an app that adds assets boots through IBootstrap"
grep -Fq "addStyle(self::APP_ID, 'talos-cloud-tokens')" "$BOOT" || fail "the token sheet must be loaded"
grep -Fq "addStyle(self::APP_ID, 'talos-cloud-rgb')" "$BOOT" || fail "the channel triplets must be loaded"
grep -Fq "addStyle(self::APP_ID, 'talos-cloud')" "$BOOT" || fail "the mapping must be loaded"
grep -Fq "addScript(self::APP_ID, 'talos-cloud-theme')" "$BOOT" || fail "the cookie reader must be loaded"

echo "      - checking the reader applies the platform's choice"
grep -Fq 'talos-cloud-theme=' "$JS" || fail "the reader must read the shared cookie"
grep -Fq "setAttribute('data-talos-cloud'" "$JS" || fail "the token sheet switches on data-talos-cloud"
grep -Fq "setAttribute('data-mode'" "$JS" || fail "the token sheet switches on data-mode"
for variant_file in src/design-system/tokens/variants/*.json; do
  variant="$(basename "$variant_file" .json)"
  grep -Fq "'$variant'" "$JS" || fail "the reader must accept the $variant variant"
done
default_variant="$(jq -r '.meta.defaultVariant' src/design-system/tokens/talos-cloud.tokens.json)"
grep -Fq "var variant = '${default_variant}';" "$JS" ||
  fail "the reader's default must be the design system's default variant"

echo "      - checking the mapping restates no colour"
if grep -nE '#[0-9a-fA-F]{3,8}\b|(rgba?|hsla?|oklch|oklab|color-mix)\([0-9]|:\s*(white|black|red|blue|green)\b' "$CSS"; then
  fail "the mapping must read the tokens, never a literal colour"
fi
for mapped in '--color-main-background: var(--background)' '--color-main-text: var(--foreground)' '--color-primary-element: var(--primary)' '--color-border: var(--border)'; do
  grep -Fq -- "$mapped" "$CSS" || fail "the mapping must carry $mapped"
done
grep -Fq -- '--color-main-background-rgb: var(--background-rgb)' "$CSS" ||
  fail "Nextcloud builds its overlays from the channel triplets"
grep -Fq -- '--image-background: none' "$CSS" ||
  fail "Nextcloud's own wallpaper must not paint over the token background"
grep -Fq -- '--color-main-background-blur: var(--surface-raised)' "$CSS" ||
  fail "dashboard panels must use the raised surface token"
grep -Fq -- '--font-face: var(--font-sans)' "$CSS" ||
  fail "Nextcloud's font face variable must carry the platform family"
grep -Fq -- '--color-text-maxcontrast-background-blur: var(--foreground-muted)' "$CSS" ||
  fail "text on blurred surfaces must use the muted foreground token"
grep -Fq -- '--color-error-text: color-mix(in srgb, var(--danger)' "$CSS" ||
  fail "error text must derive from the danger token and the foreground"
grep -Fq -- '--color-success-text: color-mix(in srgb, var(--success)' "$CSS" ||
  fail "success text must derive from the success token and the foreground"
grep -Fq -- '--color-info-text: color-mix(in srgb, var(--primary)' "$CSS" ||
  fail "info text must derive from the primary token and the foreground"
echo "      - checking the status tints and channels pass the token gate"
tmpdir="$(mktemp -d)"
trap 'rm -f "$tmpdir/tokens.css" "$tmpdir/rgb.css"; rmdir "$tmpdir"' EXIT
node src/design-system/build.mjs --out "$tmpdir/tokens.css" >/dev/null ||
  fail "the token sheet must generate"
node src/apps/nextcloud/app/tools/rgb-vars.mjs "$tmpdir/tokens.css" "$tmpdir/rgb.css" "$CSS" >/dev/null ||
  fail "the channel triplets must generate"
node tests/Integration/src/apps/nextcloud/theme-contrast.mjs "$CSS" "$tmpdir/rgb.css" ||
  fail "status text or derived channels fail the gate"
grep -Fq -- '--border-radius-container: var(--radius-lg)' "$CSS" ||
  fail "container radii must use the design-system radius scale"
grep -Fq -- '--color-scrollbar: var(--border-strong);' "$CSS" ||
  fail "the scrollbar thumb must be a single token colour"
grep -Fq -- 'scrollbar-color: var(--color-scrollbar) transparent;' "$CSS" ||
  fail "the scrollbar rule must restore the transparent track"

echo "      - checking the dashboard rules carry their declarations"
header_rule="$(awk '/^#body-user #header \{/{capture=1} capture{print} capture && /^\}/{exit}' "$CSS")"
[ -n "$header_rule" ] || fail "the dashboard header rule must be scoped to #body-user #header"
grep -Fq -- '--color-header: var(--background);' <<<"$header_rule" ||
  fail "the dashboard header gradient must use the page token"
panel_rule="$(awk '/^:root\[data-talos-cloud\] \.panel \{/{capture=1} capture{print} capture && /^\}/{exit}' "$CSS")"
[ -n "$panel_rule" ] || fail "the panel rule must be scoped to :root[data-talos-cloud] .panel"
for decl in 'background-color: var(--surface-raised);' 'border: 1px solid var(--border);' 'border-radius: var(--radius-lg);' 'box-shadow: var(--shadow-raised);'; do
  grep -Fq -- "$decl" <<<"$panel_rule" || fail "the panel rule must declare $decl"
done

echo "      - checking the reader mirrors the mode into Nextcloud's theme switch"
grep -Fq "setAttribute('data-themes'" "$JS" ||
  fail "Nextcloud's icon selection reads body[data-themes], not data-mode"
grep -Fq "setAttribute('data-theme-' + primary" "$JS" ||
  fail "Nextcloud components key dark rules on data-theme-dark/light"
grep -Fq "indexOf('data-theme-') === 0" "$JS" ||
  fail "the reader must read the server-rendered theme attributes first"
grep -Fq 'body.removeAttribute(attribute.name)' "$JS" ||
  fail "the reader must remove the server-rendered theme attributes before setting its own"
node tests/Integration/src/apps/nextcloud/theme-reader-test.mjs "$JS" >/dev/null ||
  fail "the reader must preserve Nextcloud's high-contrast and supplementary themes"

echo "      - checking the selector outranks the theming app"
grep -Fq ':root[data-talos-cloud],' "$CSS" ||
  fail "the mapping must key on the attribute, or the theming app's :root wins"
grep -Fq ':root[data-talos-cloud] body {' "$CSS" ||
  fail "the mapping must also land on body to outrank its [data-theme-*] block"
grep -Fq ":root[data-mode='dark'] body {" "$CSS" ||
  fail "the mode filter variables must also outrank body[data-theme-*]"

echo "      - checking a new account finds a Talos Cloud note, not Nextcloud's"
grep -Fq "COPY app/skeleton /usr/share/talos-cloud/skeleton" src/apps/nextcloud/Dockerfile ||
  fail "the skeleton must be in the image"
grep -Fq "skeletondirectory' => '/usr/share/talos-cloud/skeleton'" src/apps/nextcloud/k8s/helmchart.yaml ||
  fail "the instance must be pointed at it"
[ -s "src/apps/nextcloud/app/skeleton/Welcome.md" ] || fail "the skeleton carries a note"

echo "      - checking the seed dresses the instance as Talos"
grep -Fq 'occ theming:config name "Talos"' "$SEED" ||
  fail "the seed must name the instance Talos"
grep -Fq 'occ theming:config slogan "The European Cloud"' "$SEED" ||
  fail "the seed must set the tagline as the instance slogan"

echo "      - checking the generated assets are not committed"
for generated in "$APP/css/talos-cloud-tokens.css" "$APP/css/talos-cloud-rgb.css" "$APP/js/talos-cloud-theme.js"; do
  git check-ignore -q "$generated" || fail "$generated is generated by build-image.sh and must be ignored"
done

echo "    - talos_cloud_theme is valid"
