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
LAYOUT="src/design-system/components/templates/BaseLayout/BaseLayout.astro"
WITH_HEADER="src/design-system/components/templates/BaseLayoutWithHeader/BaseLayoutWithHeader.astro"
BACKOFFICE_LAYOUT="src/design-system/components/templates/BackofficeLayout/BackofficeLayout.astro"
CONTAINER="src/design-system/components/atoms/Container/Container.astro"
HEADER="src/design-system/components/molecules/SiteHeader/SiteHeader.astro"
FRAME="max-w-7xl"

for f in "$LAYOUT" "$WITH_HEADER" "$BACKOFFICE_LAYOUT" "$HEADER" "$CONTAINER"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking one header serves every page"
if ! grep -Fq '<SiteHeader slot="header" />' "$WITH_HEADER"; then
  fail "the portal layout must place the header, so every page wears it"
fi
if ! grep -Fq '<main id="main">' "$LAYOUT"; then
  fail "the base layout must own the one main element"
fi

shopt -s globstar nullglob
pages=("$PAGES_DIR"/**/*.astro)
[ "${#pages[@]}" -gt 0 ] || fail "no pages under $PAGES_DIR"

# The CMS editor is a document, not a portal page: it opens full-screen for Decap
# and wears the shared editor template instead of the portal frame. It is the one
# page allowed to skip BaseLayoutWithHeader, and it may not carry the frame either.
ADMIN_PAGE="$PAGES_DIR/admin/index.astro"
portal=()
for page in "${pages[@]}"; do
  [ "$page" = "$ADMIN_PAGE" ] && continue
  portal+=("$page")
done
[ "${#portal[@]}" -gt 0 ] || fail "no portal pages under $PAGES_DIR"

for page in "${portal[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  for owned in '<SiteHeader' '<main' '<BaseLayout '; do
    if grep -Fq "$owned" "$page"; then
      fail "$name renders $owned — the page supplies content only"
    fi
  done
done

echo "      - checking every page starts from its layout"
for page in "${portal[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  if [[ "$name" == backoffice/* ]]; then
    if ! grep -Fq '<BackofficeLayout' "$page"; then
      fail "$name does not render BackofficeLayout — a page supplies content only"
    fi
    if ! grep -Fq "from '@design-system/components/templates/BackofficeLayout'" "$page"; then
      fail "$name must import the backoffice layout from the design system"
    fi
    continue
  fi
  if ! grep -Fq '<BaseLayoutWithHeader' "$page"; then
    fail "$name does not render BaseLayoutWithHeader — a page supplies content only"
  fi
  if ! grep -Fq "from '@design-system/components/templates/BaseLayoutWithHeader'" "$page"; then
    fail "$name must import the layout from the design system"
  fi
done

echo "      - checking the backoffice layout keeps the one header and frame"
if ! grep -Fq '<SiteHeader slot="header" />' "$BACKOFFICE_LAYOUT"; then
  fail "the backoffice layout must place the portal header"
fi
if ! grep -Fq '<BaseLayout' "$BACKOFFICE_LAYOUT"; then
  fail "the backoffice layout must build from the base document"
fi
if ! grep -Fq "$FRAME" "$BACKOFFICE_LAYOUT"; then
  fail "the backoffice layout must sit in the $FRAME frame"
fi

echo "      - checking the editor is the shared document, not a page of its own"
[ -f "$ADMIN_PAGE" ] || fail "missing $ADMIN_PAGE"
if ! grep -Fq "from '@design-system/components/templates/CmsAdmin'" "$ADMIN_PAGE"; then
  fail "the editor must build from the shared template, not a copy of it"
fi
for owned in '<html' '<body' '<SiteHeader' '<main' '<script src='; do
  if grep -Fq "$owned" "$ADMIN_PAGE"; then
    fail "the editor page renders $owned — the shared template owns the document"
  fi
done

echo "      - checking the frame is one width, everywhere"
if ! grep -Fq "$FRAME" "$HEADER"; then
  fail "the header must sit in the same $FRAME frame as the pages"
fi
if ! grep -Fq "$FRAME" "$CONTAINER"; then
  fail "the shared container must be $FRAME, or the frame is not one width"
fi

for page in "${portal[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  # Backoffice pages take their frame from the backoffice layout.
  [[ "$name" == backoffice/* ]] && continue
  # The frame may be the shared container or the same width inline; what matters
  # is that the page uses the one width, not where the class sits.
  if ! grep -Fq "$FRAME" "$page" && ! grep -Fq '<Container' "$page"; then
    fail "$name frames its content outside $FRAME, which moves the page edges"
  fi
done

echo "      - checking a page narrows its content, not the frame"
# A shorter page must not shift when the scrollbar comes and goes.
if ! grep -Fq 'scrollbar-gutter: stable' src/design-system/css/theme.css; then
  fail "the gutter must be reserved, or the content shifts between pages"
fi

echo "    page frame is valid"
