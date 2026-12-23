#!/usr/bin/env bash
# The platform site is seeded from its own project, and only until it has content
# of its own: from then on the repository is the source, whether the edit came
# through the CMS or straight out of git.

set -euo pipefail

fail() {
  echo "PLATFORM SITE SEED TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that the platform site is seeded once from its own source"

SITE="src/apps/sites/platform"
SEED="src/scripts/seed-platform.sh"
MARKER="src/content/site/index.md"

[ -f "$SEED" ] || fail "missing $SEED"
[ -f "$SITE/$MARKER" ] || fail "missing $SITE/$MARKER"

echo "      - checking the platform site is seeded from its own source, once"
grep -Fq 'PLATFORM_DIR=' "$SEED" || fail "the seed must name the platform site's own source"
if ! grep -A4 'org-${PLATFORM_ORG}' "$SEED" | grep -Fq 'PLATFORM_DIR'; then
  fail "the platform repository must be seeded from PLATFORM_DIR"
fi
if ! grep -A4 'org-${PLATFORM_ORG}' "$SEED" | grep -Fq "$MARKER"; then
  fail "the platform site is seeded once: its own content file guards a re-seed"
fi

if ! grep -A2 'cp -r "${tpl}/src"' src/scripts/seed-platform.sh | grep -Fq 'scripts'; then
  fail "the seed must carry the site's scripts/: its build runs them"
fi

echo "      - checking a seeded site is kept once it has its own content"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
git init --quiet --bare --initial-branch=main "$tmp/remote.git"
# The function under test, lifted from the seed script so the real code runs.
eval "$(awk '/^seed_site\(\) \{/{copy=1} copy{print} copy && /^\}$/{exit}' "$SEED")"
TEMPLATE_DIR="$SITE"
# No forge here: the marker probe answers 404 for a fresh repository, so
# seed_site falls through to the local clone instead of erroring on set -u.
FORGEJO_URL="http://forgejo.invalid"
api() { echo 404; }
seed_site "$tmp/site" "$tmp/remote.git" test test-site "test/site" \
  "$SITE" "$MARKER" >/dev/null
[ -f "$tmp/site/$MARKER" ] || fail "a site without its own content must be seeded"
echo "# maintained by its owner" >>"$tmp/site/$MARKER"
git -C "$tmp/site" -c user.name=seed -c user.email=seed@talos-cloud.local \
  commit --quiet -am "edit" >/dev/null
git -C "$tmp/site" push --quiet origin main
seed_site "$tmp/site" "$tmp/remote.git" test test-site "test/site" \
  "$SITE" "$MARKER" >/dev/null
grep -Fq "maintained by its owner" "$tmp/site/$MARKER" ||
  fail "a site with its own content must not be overwritten"

echo "    platform site seeding contract is valid"
