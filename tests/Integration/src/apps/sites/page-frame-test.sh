#!/usr/bin/env bash
# The portal keeps its frame: one header, one content width, on every page.
#
# The header is the layout's, so no page can drop it. The width is the frame the
# header and every page share — a page narrows the content inside it, never the
# frame itself.

set -euo pipefail

fail() {
  echo "PAGE FRAME TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the portal frame on every page"

PAGES_DIR="src/apps/sites/platform/src/pages"
LAYOUT="src/apps/sites/platform/src/layouts/Layout.astro"
HEADER="src/design-system/components/molecules/SiteHeader/SiteHeader.astro"
FRAME="max-w-7xl"

for f in "$LAYOUT" "$HEADER"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking one header serves every page"
if ! grep -Fq '<SiteHeader />' "$LAYOUT"; then
  fail "the layout must render the header once, so every page wears it"
fi
if [ "$(grep -c '<SiteHeader />' "$LAYOUT")" -ne 1 ]; then
  fail "the layout must render the header exactly once"
fi

shopt -s globstar nullglob
pages=("$PAGES_DIR"/**/*.astro)
[ "${#pages[@]}" -gt 0 ] || fail "no pages under $PAGES_DIR"

for page in "${pages[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  if grep -Fq '<SiteHeader' "$page"; then
    fail "$name renders a header of its own — the layout already does"
  fi
done

echo "      - checking the frame is one width, everywhere"
if ! grep -Fq "$FRAME" "$HEADER"; then
  fail "the header must sit in the same $FRAME frame as the pages"
fi

for page in "${pages[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  mains="$(grep -c '<main' "$page" || true)"
  [ "$mains" -gt 0 ] || continue
  if [ "$mains" -ne 1 ]; then
    fail "$name has $mains main elements; a page has one"
  fi
  # The frame may be on <main> or on the sections inside it: what matters is that
  # the page uses the one width, not where the class sits.
  if ! grep -Fq "$FRAME" "$page"; then
    fail "$name frames its content outside $FRAME, which moves the page edges"
  fi
done

echo "      - checking a page narrows its content, not the frame"
# A narrower column inside the frame is how a page constrains its form; a second
# width on <main> itself is how the edges start jumping between pages.
for page in "${pages[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  width="$(grep -oE '<main[^>]*max-w-[a-z0-9]+' "$page" | grep -oE 'max-w-[a-z0-9]+' || true)"
  [ -z "$width" ] && continue
  [ "$width" = "$FRAME" ] || fail "$name frames itself at $width instead of $FRAME"
done

echo "    page frame is valid"
