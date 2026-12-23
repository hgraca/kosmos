#!/usr/bin/env bash
# The design system is the single source of every reusable design definition.
# Applications import it in place — by one specifier — and never copy a token, a
# colour or the theme layer into their own tree.

set -euo pipefail

fail() {
  echo "TALOS CLOUD TOKENS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the design system"

DS="src/design-system"
CONTRACT="$DS/tokens/talos-cloud.tokens.json"
VARIANTS="$DS/tokens/variants"
BUILD="$DS/build.mjs"
THEME="$DS/css/theme.css"
APP="src/apps/sites/platform"

for f in "$CONTRACT" "$BUILD" "$THEME" "$APP/src/styles/app.css" "$APP/astro.config.mjs" "$APP/package.json"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the shared contract"
for key in meta typography radius spacing shadow; do
  grep -q "\"$key\"" "$CONTRACT" || fail "the contract must define '$key'"
done
grep -q '"colorSpace": "oklch"' "$CONTRACT" || fail "the contract must declare oklch"

echo "      - checking every variant is complete and accessible"
node "$BUILD" --check || fail "a variant fails validation or WCAG AA"

echo "      - checking a document that names no variant still has colours"
# Decap's preview frame has no root of ours to put data-talos-cloud on, and an email
# or an embed is the same case: the contract's default variant must cover it.
tmpcss="$(mktemp)"
trap 'rm -f "$tmpcss"' EXIT
node "$BUILD" --out "$tmpcss" >/dev/null || fail "the tokens must generate"
node -e '
const css = require("fs").readFileSync(process.argv[1], "utf8");
const root = [...css.matchAll(/:root \{([^}]*)\}/g)].map((m) => m[1]);
if (!root.some((block) => block.includes("--background:"))) {
  console.error("a document that names no variant would have no palette");
  process.exit(1);
}
' "$tmpcss" || fail "a document that names no variant must wear the default variant"

echo "      - checking the default variant also answers to the operating system"
node -e '
const css = require("fs").readFileSync(process.argv[1], "utf8");
if (!/@media \(prefers-color-scheme: dark\) \{[^@]*:root:not\(\[data-mode="light"\]\)/.test(css)) {
  console.error("a document that names no variant would not follow the OS into dark");
  process.exit(1);
}
' "$tmpcss" || fail "the default variant must follow prefers-color-scheme"

echo "      - checking the variants stay recognisably different"
mapfile -t names < <(ls "$VARIANTS"/*.json | xargs -n1 basename | sed 's/\.json$//')
[ "${#names[@]}" -ge 3 ] || fail "expected at least three variants, found ${#names[@]}"
primaries=""
for n in "${names[@]}"; do
  p="$(node -e "console.log(require('./$VARIANTS/' + process.argv[1]).light.primary)" "$n.json")"
  grep -qxF "$p" <<<"$primaries" && fail "variants $n and another share a primary colour"
  primaries="$primaries$p"$'\n'
done

echo "      - checking the theme layer is shared, not restated"
for token in background surface foreground primary accent border muted; do
  grep -q -- "--color-$token:" "$THEME" || fail "theme.css must map the '$token' token"
done
grep -q '@theme inline' "$THEME" || fail "theme.css must expose semantic utilities"
if grep -q -- '--color-background:' "$APP/src/styles/app.css"; then
  fail "the app must not restate the token mapping; import theme.css instead"
fi

echo "      - checking the app consumes the design system in place"
grep -q '@design-system/dist/tokens.css' "$APP/src/styles/app.css" ||
  fail "app.css must import the generated tokens by specifier"
grep -q '@design-system/css/theme.css' "$APP/src/styles/app.css" ||
  fail "app.css must import the shared theme layer by specifier"
grep -q "'@design-system'" "$APP/astro.config.mjs" ||
  fail "the app must alias the design system rather than copy it"
grep -q 'findDesignSystem' "$APP/astro.config.mjs" ||
  fail "the alias must resolve the design system wherever it sits"
[ -f "$APP/scripts/design-system.mjs" ] || fail "the resolver must exist"
node -e "
  import('./$APP/scripts/design-system.mjs').then((m) => {
    const found = m.findDesignSystem(process.cwd());
    if (!found || !found.endsWith('src/design-system')) { console.error('resolver found: ' + found); process.exit(1); }
  });
" || fail "the resolver must find src/design-system"

echo "      - checking the component tiers are structured and colocated"
for tier in atoms molecules; do
  [ -d "$DS/components/$tier" ] || fail "missing components/$tier"
done
components_found=0
for dir in "$DS"/components/*/*/; do
  [ -d "$dir" ] || continue
  name="$(basename "$dir")"
  components_found=$((components_found + 1))
  [ -f "$dir/$name.astro" ] || fail "$name must colocate its .astro file"
  [ -f "$dir/index.ts" ] || fail "$name must carry a barrel index"
done
[ "$components_found" -ge 2 ] || fail "expected the design system to own components"
if grep -qE "import .*from '\.\./\.\./molecules" "$DS/components/atoms/"*.astro 2>/dev/null; then
  fail "an atom must not import a molecule: compose downward only"
fi
grep -q "@design-system/components/atoms/AudienceMock" "$APP/src/pages/index.astro" ||
  fail "the page must import components from the design system"
grep -q "@design-system/components/molecules/AppWindow" "$APP/src/pages/index.astro" ||
  fail "the page must import components from the design system"

echo "      - checking the system scans its own components"
# Tailwind scans from the application directory, so without this the classes used
# only inside design-system components are missing from a production build.
grep -q '@source "../components"' "$THEME" ||
  fail "theme.css must declare the system's components as a Tailwind source"

echo "      - checking application code uses semantic tokens, not palette classes"
if grep -rqE 'base-(100|200|300|content)' \
  "$APP/src/pages" "$APP/src/components" "$APP/src/layouts"; then
  fail "application code must use semantic tokens, not palette classes"
fi

echo "      - checking the app generates tokens before it builds"
grep -q 'build-tokens.mjs' "$APP/package.json" ||
  fail "the build must regenerate the tokens first"

echo "      - checking a seeded site receives the design system"
grep -q 'shared="${8:-}"' src/scripts/seed-platform.sh ||
  fail "seed_site must accept shared dirs"
if ! grep -A4 'org-${PLATFORM_ORG}' src/scripts/seed-platform.sh | grep -Fq '"src/design-system"'; then
  fail "the platform site must be seeded with src/design-system"
fi

echo "    design system is valid"
