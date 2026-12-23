#!/usr/bin/env bash
# The platform site is its own Astro project: every word of copy lives in a
# content file the CMS edits, so nothing about the page is baked into a template
# shared with the sites a person or an organisation gets.

set -euo pipefail

fail() {
  echo "PLATFORM SITE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the platform site"

SITE="src/apps/sites/platform"
TEMPLATE="src/apps/sites/template"
CONTENT="$SITE/src/content/site/index.md"
PAGE="$SITE/src/pages/index.astro"
CSS="$SITE/src/styles/app.css"
DECAP="$SITE/public/admin/config.yml"

for f in "$SITE/package.json" "$SITE/astro.config.mjs" "$CONTENT" "$PAGE" "$CSS" "$DECAP"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the platform site is built on the shared tokens"
for dep in daisyui tailwindcss @tailwindcss/vite; do
  grep -Fq "\"$dep\"" "$SITE/package.json" || fail "$dep must be a dependency of the platform site"
done
for dep in daisyui tailwindcss @tailwindcss/vite; do
  if grep -Fq "\"$dep\"" "$TEMPLATE/package.json"; then
    fail "$dep belongs to the platform site alone, not to every site's template"
  fi
done
grep -Fq '@tailwindcss/vite' "$SITE/astro.config.mjs" ||
  fail "Tailwind must be built through the Vite plugin"
grep -Fq '@import "tailwindcss"' "$CSS" || fail "the stylesheet must import Tailwind"
grep -Fq '@design-system/dist/tokens.css' "$CSS" || fail "the stylesheet must import the generated tokens"
grep -Fq '@design-system/css/theme.css' "$CSS" || fail "the stylesheet must import the shared theme layer"
grep -Fq 'themes: false' "$CSS" ||
  fail "daisyUI must not ship its own palettes: the tokens own the colour"

echo "      - checking every word of copy lives in the content file"
for key in title description badge headline intro primaryCta secondaryCta stats tester suite audience migration compare commitments faq footerTagline footerNote; do
  grep -Eq "^${key}:" "$CONTENT" || fail "the content file must carry '$key'"
done
grep -Fq 'Talos Cloud — The European Cloud SaaS' "$CONTENT" || fail "the headline must be the platform's"

echo "      - checking the page renders the content rather than restating it"
for key in badge headline intro primaryCta secondaryCta stats tester suite audience migration compare commitments faq footerTagline footerNote; do
  grep -Fq "frontmatter.${key}" "$PAGE" || fail "the page must render frontmatter.${key}"
done

echo "      - checking the CMS edits that same file"
grep -Fq 'src/content/site/index.md' "$DECAP" || fail "the CMS must edit the landing content file"
for key in badge headline intro primaryCta secondaryCta stats tester suite audience migration compare commitments faq footerTagline footerNote; do
  grep -Eq "name: ${key}(,|$)" "$DECAP" || fail "the CMS must expose a '$key' field"
done
grep -Eq '^[[:space:]]*repo: ' "$DECAP" || fail "the seed rewrites the CMS repository, so it must be declared"
# Decap refuses to load a config without these, so the page would be un-editable.
for key in media_folder public_folder; do
  grep -Eq "^${key}: " "$DECAP" || fail "the CMS config needs a top-level '$key'"
done

echo "    platform site contract is valid"
