#!/usr/bin/env bash
# Every seeded site — a user's and an organisation's — wears the design system:
# the template composes the shared tokens in plain CSS, and the seed carries the
# design system into the repository the site is built from.
#
# The design system and the platform page are checked by tokens-test.sh and
# design-system-usage-test.sh; this is the template half the seed copies into
# `<user>/site` and `<org>/website`.

set -euo pipefail

fail() {
  echo "TEMPLATE TOKENS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the user-site template is built on the design system"

TEMPLATE="src/apps/sites/template"
RESOLVER="$TEMPLATE/scripts/design-system.mjs"
TOKENS="$TEMPLATE/scripts/build-tokens.mjs"
STYLES="$TEMPLATE/src/styles/site.css"
PAGE="$TEMPLATE/src/pages/index.astro"
CONFIG="$TEMPLATE/astro.config.mjs"
PACKAGE="$TEMPLATE/package.json"
SEED="src/scripts/seed-platform.sh"

for f in "$RESOLVER" "$TOKENS" "$STYLES" "$PAGE" "$CONFIG" "$PACKAGE" "$SEED"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the build generates the tokens before it builds"
grep -Fq 'node scripts/build-tokens.mjs && astro build' "$PACKAGE" ||
  fail "the template build must generate the tokens before it builds"
grep -Fq 'node scripts/build-tokens.mjs && astro dev' "$PACKAGE" ||
  fail "the template dev server must generate the tokens before it starts"

echo "      - checking the one alias resolves the shared design system"
grep -Fq "from './scripts/design-system.mjs'" "$CONFIG" ||
  fail "astro.config.mjs must locate the design system through the shared resolver"
grep -Fq "'@design-system': designSystem" "$CONFIG" ||
  fail "astro.config.mjs must alias @design-system to the resolved design system"

echo "      - checking the stylesheet imports and uses the tokens"
grep -Fq '@import "@design-system/dist/tokens.css";' "$STYLES" ||
  fail "site.css must import the generated token stylesheet"
grep -Fq '@import "@fontsource-variable/inter";' "$STYLES" ||
  fail "site.css must load the Inter typeface the token stack names first"
grep -Fq "'Inter Variable'" src/design-system/tokens/talos-cloud.tokens.json ||
  fail "the shared font stack must name the loaded Inter Variable face"
for token in \
  'var(--background)' 'var(--foreground)' 'var(--primary)' \
  'var(--primary-muted)' 'var(--border)' 'var(--ring)' \
  'var(--font-sans)' 'var(--text-body)' 'var(--text-display)' 'var(--text-small)' \
  'var(--spacing-xl)' 'var(--spacing-lg)' 'var(--spacing-md)' 'var(--spacing-sm)'; do
  grep -Fq "$token" "$STYLES" || fail "site.css must colour, size and space from the tokens ($token)"
done

echo "      - checking the page composes the stylesheet, not an inline palette"
grep -Fq "import '../styles/site.css';" "$PAGE" ||
  fail "index.astro must import the token stylesheet"
if grep -Fq '<style>' "$PAGE"; then
  fail "index.astro still carries an inline stylesheet — the tokens replace it"
fi
grep -Fq 'data-talos-cloud' "$PAGE" ||
  fail "the page must set data-talos-cloud so the tokens resolve"
grep -Fq '<title>Talos</title>' "$PAGE" || fail "the template title must read Talos"
grep -Fq '<h1>Talos</h1>' "$PAGE" || fail "the template wordmark must read Talos"
grep -Fq 'talos-cloud-theme' "$PAGE" ||
  fail "the page must read the shared talos-cloud-theme cookie, so a site matches the platform"

echo "      - checking the seed carries the design system into every site"
# A user's site and an organisation's are both seeded from this template, so both
# calls must pass src/design-system as a shared directory.
grep -Fq '"astro.config.mjs" "src/design-system"' "$SEED" ||
  fail "the seed must copy src/design-system into a seeded user site"
if ! grep -A6 -F 'org-${org}' "$SEED" | grep -Fq '"src/design-system"'; then
  fail "the seed must copy src/design-system into a seeded organisation site"
fi
grep -Fq 'missing shared dir' "$SEED" ||
  fail "a missing shared dir must fail the seed, not ship a repository that cannot build"

echo "      - checking a seeded template really resolves and builds the tokens"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
git init --quiet --bare --initial-branch=main "$tmp/remote.git"
# The function under test, lifted from the seed script so the real code runs.
eval "$(awk '/^seed_site\(\) \{/{copy=1} copy{print} copy && /^\}$/{exit}' "$SEED")"
seed_site "$tmp/site" "$tmp/remote.git" test test-site "test/site" \
  "$TEMPLATE" "" "src/design-system" >/dev/null
# Resolve the design system the way the built site does, rather than assume
# where the copy landed: the resolver, not this test, knows the destination.
ds="$(node -e "import('$tmp/site/scripts/design-system.mjs').then(m => process.stdout.write(m.findDesignSystem('$tmp/site') || ''))")"
[ -n "$ds" ] || fail "the seeded site cannot resolve the design system"
[ -f "$ds/tokens/talos-cloud.tokens.json" ] || fail "the resolved design system has no tokens"
( cd "$tmp/site" && node scripts/build-tokens.mjs >/dev/null 2>&1 ) ||
  fail "the seeded site's token build must run against the copied design system"
[ -f "$ds/dist/tokens.css" ] || fail "the token build must produce the generated stylesheet"

echo "    user-site template tokens are valid"
