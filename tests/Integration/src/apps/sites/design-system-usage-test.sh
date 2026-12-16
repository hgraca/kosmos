#!/usr/bin/env bash
# A page composes the design system; it never writes a control of its own.
#
# The rule is in the project memory. This is the check that it still holds: every
# page of the platform, and no page may carry raw control markup or a private copy
# of a control's classes.

set -euo pipefail

fail() {
  echo "DESIGN-SYSTEM USAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that every page is built from the design system"

PAGES_DIR="src/apps/sites/platform/src/pages"
[ -d "$PAGES_DIR" ] || fail "missing $PAGES_DIR"

shopt -s globstar nullglob
pages=("$PAGES_DIR"/**/*.astro)
[ "${#pages[@]}" -gt 0 ] || fail "no pages under $PAGES_DIR"

echo "      - checking no page writes a control of its own"
for page in "${pages[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  for tag in '<button' '<input' '<select' '<textarea' '<main'; do
    if grep -Fq "$tag" "$page"; then
      fail "$name renders $tag — it comes from the layout or an atom"
    fi
  done
done

echo "      - checking no page writes the portal chrome of its own"
for page in "${pages[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  if grep -Fq '<header' "$page"; then
    fail "$name renders <header> — the layout owns the portal header"
  fi
done
WITH_HEADER="src/design-system/components/templates/BaseLayoutWithHeader/BaseLayoutWithHeader.astro"
if ! grep -Fq '<SiteHeader slot="header" />' "$WITH_HEADER"; then
  fail "the portal layout must place the header, or no page has one"
fi

echo "      - checking no page keeps a private copy of a control's classes"
# These names were each a copy of a component's appearance before the rule.
for page in "${pages[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  if grep -Eq '^const (button|label|hint|field|card|cardQuiet|reach|eyebrow) =' "$page"; then
    fail "$name defines its own control classes — import the component instead"
  fi
done

echo "      - checking the controls a page does use come from the system"
for page in "${pages[@]}"; do
  name="${page#"$PAGES_DIR"/}"
  # Anything imported to render a control must come from the design system.
  while IFS= read -r imported; do
    [ -n "$imported" ] || continue
    case "$imported" in
      @design-system/*) ;;
      *) fail "$name imports $imported — controls come from @design-system" ;;
    esac
  done < <(grep -oE "from '[^']+'" "$page" | sed "s/from '//; s/'$//" |
    grep -E 'components/(atoms|molecules)/' || true)
done

echo "      - checking a hidden field label stays in the accessibility tree"
TEXTFIELD="src/design-system/components/atoms/TextField/TextField.astro"
if ! grep -Fq "hideLabel && 'sr-only'" "$TEXTFIELD"; then
  fail "TextField's hideLabel must render the label sr-only, not drop it"
fi

echo "    design-system usage is valid"
