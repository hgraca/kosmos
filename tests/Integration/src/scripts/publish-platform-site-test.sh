#!/usr/bin/env bash
# The platform site reaches the live cluster only by being published into its own
# repository: seeding runs once and then leaves the repository alone. These are
# the copy rules, tested without a cluster.

set -euo pipefail

fail() {
  echo "PUBLISH PLATFORM SITE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the platform site publish rules"

SCRIPT="src/scripts/publish-platform-site.sh"
[ -x "$SCRIPT" ] || fail "missing or not executable: $SCRIPT"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
repo="$work/repo"
mkdir -p "$repo/src/content/site" "$repo/node_modules/pkg" "$repo/dist"
printf -- '---\ntitle: Edited in the CMS\n---\n\nCMS EDIT\n' >"$repo/src/content/site/index.md"
: >"$repo/node_modules/pkg/index.js"
: >"$repo/dist/index.html"

echo "      - checking the code and the design system are copied in place"
bash "$SCRIPT" stage "$repo"
for path in \
  package.json package-lock.json astro.config.mjs \
  scripts/build-tokens.mjs src/pages/index.astro src/styles/app.css \
  design-system/tokens/talos-cloud.tokens.json design-system/css/theme.css \
  design-system/components/molecules/AppWindow/AppWindow.astro .gitignore; do
  [ -e "$repo/$path" ] || fail "the stage step must produce $path"
done

echo "      - checking content written through the CMS survives a publish"
grep -Fq "CMS EDIT" "$repo/src/content/site/index.md" ||
  fail "src/content must be left as the CMS has it"
[ -f "$repo/src/pages/index.astro" ] || fail "the page must still be copied"

echo "      - checking build output is neither copied nor tracked"
[ ! -e "$repo/design-system/dist" ] || fail "generated tokens must not be copied"
grep -qx 'node_modules/' "$repo/.gitignore" || fail ".gitignore must ignore node_modules"
grep -qx 'design-system/dist/' "$repo/.gitignore" || fail ".gitignore must ignore generated tokens"

echo "      - checking a file the branch dropped does not survive the stage"
printf 'stale\n' >"$repo/src/pages/removed.astro"
printf 'stale\n' >"$repo/scripts/removed.mjs"
bash "$SCRIPT" stage "$repo"
[ ! -e "$repo/src/pages/removed.astro" ] ||
  fail "a page the branch removed must not be published again"
[ ! -e "$repo/scripts/removed.mjs" ] ||
  fail "a script the branch removed must not be published again"

echo "      - checking --with-content takes the repository's copy deliberately"
bash "$SCRIPT" stage "$repo" --with-content
if grep -Fq "CMS EDIT" "$repo/src/content/site/index.md"; then
  fail "--with-content must replace the content with this repository's copy"
fi

echo "      - checking the make target exists and runs the publish step"
grep -q '^sites-publish:' Makefile || fail "Makefile must expose sites-publish"
grep -q 'publish-platform-site.sh publish' Makefile ||
  fail "sites-publish must run the publish step"

echo "      - checking a branch instance publishes onto its own ref"
grep -Fq -- '--ref <branch>' "$SCRIPT" || fail "the usage must name --ref"
grep -Fq 'HEAD:refs/heads/${ref}' "$SCRIPT" ||
  fail "publish must push the ref it was given, never main unconditionally"
grep -Fq 'changes nothing in the site' "$SCRIPT" ||
  fail "an unchanged branch must still get its ref, or its instance serves nothing"

echo "    platform site publish rules are valid"
