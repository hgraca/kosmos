#!/usr/bin/env bash
# Transparency pages: /privacy, /terms, /cookies, /imprint, their shared content
# modules, the footer links and the Keycloak login-theme links.

set -euo pipefail

fail() {
  echo "LEGAL PAGES TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the legal pages, shared content and links"

PAGES="src/apps/sites/platform/src/pages"
LEGAL="src/apps/sites/platform/src/legal"
DESIGN="src/design-system/components"
CONTENT="src/apps/sites/platform/src/content/site/index.md"

for f in "$PAGES/privacy.astro" "$PAGES/terms.astro" "$PAGES/cookies.astro" \
  "$PAGES/imprint.astro" "$LEGAL/privacy.mjs" "$LEGAL/terms.mjs" \
  "$LEGAL/cookies.mjs" "$LEGAL/imprint.mjs"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking each page uses the portal frame and legal module"
for page in privacy terms cookies imprint; do
  file="$PAGES/$page.astro"
  grep -Fq "from '@design-system/components/templates/BaseLayoutWithHeader'" "$file" ||
    fail "$page must use BaseLayoutWithHeader"
  grep -Fq '<BaseLayoutWithHeader' "$file" ||
    fail "$page must render BaseLayoutWithHeader"
  grep -Fq "from '../legal/${page}.mjs'" "$file" ||
    fail "$page must source its content from ../legal/${page}.mjs"
done

echo "      - checking the privacy notice carries the Art. 13 elements"
for marker in 'Who we are' 'What we process and why' 'Lawful bases' \
  'Art. 13(2)(e)' 'Recipients and transfers' 'How long we keep it' \
  'Your rights' 'Art. 13(2)(d)' 'Autoriteit Persoonsgegevens' \
  'No automated decisions'; do
  grep -Fq "$marker" "$LEGAL/privacy.mjs" || fail "privacy notice is missing: $marker"
done
grep -Fq 'contractual requirement' "$LEGAL/privacy.mjs" ||
  fail "privacy notice must state the contractual requirement (Art. 13(2)(e))"

echo "      - checking the cookie policy lists every cookie"
for cookie in talos_cloud_cms 'talos_cloud_cms_<ref>' 'talos_cloud_cms_<ref>_state' \
  talos_cloud_login_state talos-cloud-theme _oauth2_proxy _traefik_oauth2 Keycloak \
  Nextcloud Forgejo; do
  grep -Fq "$cookie" "$LEGAL/cookies.mjs" || fail "cookie policy is missing $cookie"
done
grep -Fq 'talos_cloud_cms_state_<ref>' "$LEGAL/cookies.mjs" &&
  fail "the preview state cookie is talos_cloud_cms_<ref>_state, not talos_cloud_cms_state_<ref>"
grep -Fq 'legalParts(point.text)' "$PAGES/index.astro" &&
  grep -Fq 'legalParts(item.answer)' "$PAGES/index.astro" ||
  fail "the landing page must render legal references as links"
grep -Fq 'No analytics' "$LEGAL/cookies.mjs" ||
  fail "cookie policy must state there is no analytics or tracking"

echo "      - checking terms have a single source with the sign-up dialog"
SIGNUP="$PAGES/signup.astro"
grep -Fq 'export const TERMS_VERSION' "$LEGAL/terms.mjs" ||
  fail "terms.mjs must export TERMS_VERSION"
grep -Fq 'TERMS_SECTIONS' "$LEGAL/terms.mjs" ||
  fail "terms.mjs must export TERMS_SECTIONS"
grep -Fq "from '../legal/terms.mjs'" "$SIGNUP" ||
  fail "sign-up must render the shared terms sections"
grep -Fq 'TERMS_SECTIONS.map' "$SIGNUP" ||
  fail "sign-up dialog must map the shared terms sections"
if grep -Fq 'You must give accurate details' "$SIGNUP"; then
  fail "sign-up must not keep a copy of the terms copy"
fi
grep -Fq 'href="/privacy"' "$SIGNUP" ||
  fail "sign-up must link the privacy notice"
grep -Fq "from '../legal/terms.mjs'" "$PAGES/terms.astro" ||
  fail "/terms must render the shared terms"
grep -Fq 'href={`https://${PLATFORM_DOMAIN}/privacy`}' \
  src/apps/sites/template/src/pages/index.astro ||
  fail "tenant template footer must link the absolute privacy URL"
for path in privacy terms cookies imprint; do
  grep -Fq "https://\${PLATFORM_DOMAIN}/${path}" src/apps/sites/template/src/pages/index.astro ||
    fail "tenant template footer must link the derived platform domain for /${path}"
done

echo "      - checking the footer and Keycloak login links"
grep -Fq 'export { default as SiteFooter }' "$DESIGN/molecules/SiteFooter/index.ts" ||
  fail "SiteFooter barrel must export the molecule"
grep -Fq "from '../../molecules/SiteFooter'" "$DESIGN/templates/BaseLayoutWithHeader/BaseLayoutWithHeader.astro" ||
  fail "BaseLayoutWithHeader must render the footer"
grep -Fq '<SiteFooter />' "$DESIGN/templates/BaseLayoutWithHeader/BaseLayoutWithHeader.astro" ||
  fail "BaseLayoutWithHeader must render SiteFooter"
grep -Fq '<SiteFooter />' "$DESIGN/templates/BackofficeLayout/BackofficeLayout.astro" ||
  fail "BackofficeLayout must render SiteFooter"
grep -Fq '<a href="https://__DOMAIN__/privacy">Privacy</a>' \
  src/apps/keycloak/theme/login/footer.ftl ||
  fail "Keycloak login footer must link the privacy notice on the rendered domain"
grep -Fq 's|__DOMAIN__|${PLATFORM_DOMAIN}|g' src/apps/keycloak/scripts/set-config.sh ||
  fail "set-config.sh must render the footer's domain placeholder"
grep -Fq 'login-footer.ftl' src/apps/keycloak/scripts/set-config.sh ||
  fail "set-config.sh must package footer.ftl into keycloak-theme"
grep -Fq 'key: login-footer.ftl' src/apps/keycloak/k8s/keycloak.yaml ||
  fail "keycloak.yaml must project login-footer.ftl into login/footer.ftl"
grep -Fq 'path: login/footer.ftl' src/apps/keycloak/k8s/keycloak.yaml ||
  fail "keycloak.yaml must place the footer at login/footer.ftl"

echo "      - checking the compliance claims are accurate"
if grep -Fq 'GDPR by design' "$CONTENT" || grep -Fq 'Is Talos Cloud GDPR-compliant?' "$CONTENT"; then
  fail "remove the unsubstantiated GDPR claim"
fi
grep -Fq '/privacy' "$CONTENT" || fail "site copy must link /privacy"
grep -Fq '/terms' "$CONTENT" || fail "site copy must link /terms"

echo "      - checking the published platform stage carries the legal module"
grep -Fq 'COPY platform/src/legal ./legal/' src/apps/sites/Dockerfile ||
  fail "the sites image must carry platform/src/legal"
tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT
bash src/scripts/publish-platform-site.sh stage "$tmp"
[ -f "$tmp/src/legal/terms.mjs" ] ||
  fail "the staged published site must carry src/legal/terms.mjs"
[ ! -e "$tmp/src/content" ] ||
  fail "the default stage must leave content/ as the CMS has it"

echo "    legal pages contract is valid"
