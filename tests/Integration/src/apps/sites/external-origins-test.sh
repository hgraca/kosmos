#!/usr/bin/env bash
# Third-party transfers: Decap CMS is vendored and served locally, no page loads
# an external origin, and existing tenant repositories can be updated by script.

set -euo pipefail

fail() {
  echo "EXTERNAL ORIGINS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the vendored admin bundle and external-origin guard"

ADMIN="src/design-system/components/templates/CmsAdmin/CmsAdmin.astro"
PUBLISH="src/scripts/publish-tenant-sites.sh"
README="src/apps/sites/README.md"
SEEDER="src/apps/seeder/README.md"
DIGEST="b96249532ab219c5a78b57ed4ac05eb92e6446819ac217ced6f81318a0d98e70"

for f in "$ADMIN" "$PUBLISH" "$README" "$SEEDER" \
  src/apps/sites/platform/public/admin/decap-cms.js \
  src/apps/sites/template/public/admin/decap-cms.js \
  src/apps/sites/platform/public/admin/decap-cms.js.LICENSE.txt \
  src/apps/sites/template/public/admin/decap-cms.js.LICENSE.txt \
  src/apps/sites/test/external-origins.test.js; do
  [ -f "$f" ] || fail "missing $f"
done
[ -x "$PUBLISH" ] || fail "$PUBLISH must be executable"

echo "      - checking the admin page loads the bundle locally and pins it"
grep -Fq '<script src="/admin/decap-cms.js" is:inline></script>' "$ADMIN" ||
  fail "the admin document must load the bundle from its own origin"
if grep -Fq 'unpkg.com' "$ADMIN"; then
  fail "the admin document must not reference unpkg.com"
fi
for bundle in \
  src/apps/sites/platform/public/admin/decap-cms.js \
  src/apps/sites/template/public/admin/decap-cms.js; do
  [ "$(sha256sum "$bundle" | awk '{print $1}')" = "$DIGEST" ] ||
    fail "$bundle must match the pinned decap-cms@3.17.3 digest"
done
grep -Fq "$DIGEST" "$README" || fail "the README must record the bundle digest"
grep -Fq 'publish-tenant-sites.sh' "$README" ||
  fail "the README must document the tenant publish script"
grep -Fq 'publish-tenant-sites.sh' "$SEEDER" ||
  fail "the seeder README must carry the tenant publish runbook"
grep -Fq 'unpkg.com' "$SEEDER" && fail "the seeder runbook still names unpkg.com" || true

echo "      - checking no source page loads an external origin"
if grep -rnE '(src|href)="https?://' src/design-system/components src/apps/sites/platform/src src/apps/sites/template/src |
  grep -vE 'talos-cloud\.local' >/dev/null; then
  fail "a page still references an external origin"
fi

echo "      - checking the tenant publish script stages the shared files"
tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT
mkdir -p "$tmp/site/public/admin"
printf 'repo: owner/site\n' > "$tmp/site/public/admin/config.yml"
bash "$PUBLISH" stage "$tmp/site"
[ -d "$tmp/site/src/design-system/components" ] ||
  fail "stage must copy the design system into src/design-system"
[ -f "$tmp/site/public/admin/decap-cms.js" ] || fail "stage must copy the Decap bundle"
[ -f "$tmp/site/public/admin/decap-cms.js.LICENSE.txt" ] ||
  fail "stage must copy the Decap licence notice"
[ -f "$tmp/site/public/admin/config.yml" ] || fail "stage must keep the tenant config.yml"
[ "$(sha256sum "$tmp/site/public/admin/decap-cms.js" | awk '{print $1}')" = "$DIGEST" ] ||
  fail "staged bundle must match the digest"
grep -Fq 'rsync -a --delete --exclude dist/' "$PUBLISH" ||
  fail "stage must replace the shared design system"
grep -Fq '${dest}/src/design-system/' "$PUBLISH" ||
  fail "stage must target the seeded src/design-system path"
grep -Fq 'refs/heads/main' "$PUBLISH" ||
  fail "publish must push the repository's main branch"
grep -Fq 'sites-sync' "$PUBLISH" ||
  fail "the publish script must reuse the sites-sync forge token"
grep -Fq 'forge-token' "$PUBLISH" ||
  fail "the publish script must read the forge-token key"
if grep -Fq 'generate-access-token' "$PUBLISH"; then
  fail "the publish script must not mint new credentials"
fi
if grep -Fq '${token}@' "$PUBLISH"; then
  fail "the publish script must not put the token in a remote URL"
fi
grep -Fq 'remote="https://git.${PLATFORM_DOMAIN}/${owner}/${repo}.git"' "$PUBLISH" ||
  fail "the publish script must keep the remote URL free of credentials"
if grep -Fq '.extraheader' "$PUBLISH"; then
  fail "the publish script must not put the credential in git arguments"
fi
grep -Fq 'GIT_ASKPASS' "$PUBLISH" ||
  fail "the publish script must authenticate through askpass"
grep -Fq 'dir="${WORK}/${owner}/${repo}"' "$PUBLISH" ||
  fail "the publish script must use a collision-free work path"
grep -Fq 'rm -r "${dir}"' "$PUBLISH" ||
  fail "the publish script must clean its work directory"

echo "    external-origin and tenant-publish contract is valid"
