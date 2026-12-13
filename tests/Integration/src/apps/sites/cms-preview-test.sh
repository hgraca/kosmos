#!/usr/bin/env bash
# The CMS preview pane reads like the site it edits. Decap exposes exactly two
# hooks for that — a stylesheet for the preview and a template per collection —
# so the site hands it its own stylesheet and mirrors its own article.
#
# The document around it is one shared template: the session shim, the pinned
# bundle and the init are the same for the platform site and for every seeded
# one, so neither app writes its own.

set -euo pipefail

fail() {
  echo "SITES CMS-PREVIEW TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the CMS preview wears the site's design"

TEMPLATE="src/apps/sites/template"
PLATFORM="src/apps/sites/platform"
PAGE="$TEMPLATE/src/pages/admin/index.astro"
PLATFORM_PAGE="$PLATFORM/src/pages/admin/index.astro"
STYLES="$TEMPLATE/src/styles/site.css"
CONFIG="$TEMPLATE/public/admin/config.yml"
ADMIN="src/design-system/components/templates/CmsAdmin/CmsAdmin.astro"

for f in "$PAGE" "$PLATFORM_PAGE" "$STYLES" "$CONFIG" "$ADMIN"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking one document serves every site's editor"
for app in "$TEMPLATE" "$PLATFORM"; do
  if [ -e "$app/public/admin/index.html" ]; then
    fail "$app serves a hand-written /admin/ — the shared template builds it"
  fi
  if grep -Fq '<script' "$app/public/admin/config.yml"; then
    fail "$app kept the shim beside its config — the template owns it"
  fi
done
for page in "$PAGE" "$PLATFORM_PAGE"; do
  grep -Fq "from '@design-system/components/templates/CmsAdmin'" "$page" ||
    fail "$page must build its editor from the shared template"
done

echo "      - checking the preview is styled by the site itself"
grep -Fq "from '../../styles/site.css?url'" "$PAGE" ||
  fail "the admin page must import the site's stylesheet as a url"
grep -Fq 'CMS.registerPreviewStyle(previewStyle)' "$PAGE" ||
  fail "the preview must be styled by the site's own stylesheet"
if grep -Fq '<style>' "$PAGE"; then
  fail "the admin page must not carry a copy of the site's styles"
fi

echo "      - checking the preview shows the entry as the site renders it"
grep -Fq "CMS.registerPreviewTemplate('pages'" "$PAGE" ||
  fail "the pages collection needs a preview template"
grep -Fq "widgetFor('body')" "$PAGE" ||
  fail "the preview must render the edited body, not a field list"
grep -Fq "'tagline'" "$PAGE" ||
  fail "the preview must compose the classes the site's stylesheet styles"

echo "      - checking Decap starts only once the session is seeded"
grep -Fq 'window.CMS_MANUAL_INIT = true' "$ADMIN" ||
  fail "the template must hold Decap's init, or it starts before the session"
grep -Fq 'ready !== false && CMS.init()' "$ADMIN" ||
  fail "init must wait on the session the shim started, and skip a redirect"
grep -Fq 'return leave('"'"'/admin/auth/logout'"'"');' "$ADMIN" ||
  fail "a logout redirect must not leave init running behind it"
grep -Fq 'return leave('"'"'/admin/auth/start'"'"');' "$ADMIN" ||
  fail "a sign-in redirect must not leave init running behind it"

echo "      - checking the document keeps the order the editors rely on"
decap="$(grep -nm1 'script src="https://unpkg.com/decap-cms' "$ADMIN" | cut -d: -f1)"
shim="$(grep -nm1 'admin/auth/session' "$ADMIN" | cut -d: -f1)"
slot="$(grep -nm1 '<slot />' "$ADMIN" | cut -d: -f1)"
init="$(grep -nm1 'CMS.init()' "$ADMIN" | cut -d: -f1)"
for n in "$decap" "$shim" "$slot" "$init"; do
  [ -n "$n" ] || fail "the template must load Decap, seed the session, take the preview and init"
done
[ "$shim" -lt "$decap" ] ||
  fail "the session must be seeded before the bundle is even parsed"
[ "$decap" -lt "$slot" ] ||
  fail "a site's preview is registered on a global Decap provides; the bundle comes first"
[ "$slot" -lt "$init" ] ||
  fail "init must follow the slot, or the preview registers on a started CMS"

# Source order is not execution order here: Astro defers a processed script and
# leaves an inline one alone, so the tags must say which is which.
decap_tag="$(sed -n "${decap}p" "$ADMIN")"
case "$decap_tag" in
  *is:inline*) ;;
  *) fail "the Decap bundle must stay a classic script, not a deferred module" ;;
esac
script_tag="$(awk -v line="$shim" 'NR < line && /<script/ { tag = $0 } NR == line { print tag }' "$ADMIN")"
case "$script_tag" in
  *is:inline*) ;;
  *) fail "the session shim must stay inline, or it runs after Decap initialises" ;;
esac

echo "    CMS preview contract is valid"
