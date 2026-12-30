#!/usr/bin/env bash
# The Inbuxa Admin console is a derived image module for staging and prod only:
# pinned upstream, themed build, generated inputs not committed.

set -euo pipefail

fail() {
  echo "INBUXA ADMIN SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the inbuxa-admin scaffold and environment scope"

APP="src/apps/inbuxa-admin"

for path in \
  "$APP/README.md" \
  "$APP/ENVIRONMENTS" \
  "$APP/Dockerfile" \
  "$APP/scripts/build-image.sh" \
  "$APP/app/talos-cloud-theme.css" \
  "$APP/app/talos-cloud-theme-sync.js" \
  "$APP/app/tools/alias-tokens.mjs" \
  "$APP/app/entrypoint/50-inbuxa-admin-sso.sh" \
  "$APP/k8s/inbuxa-admin.yaml" \
  "$APP/k8s/oauth2-proxy.yaml" \
  "$APP/k8s/network-policy.yaml" \
  "src/design-system/js/talos-cloud-theme-cookie.js"; do
  [ -e "$path" ] || fail "missing required inbuxa-admin path: $path"
done
[ -x "$APP/scripts/build-image.sh" ] || fail "$APP/scripts/build-image.sh must be executable"

echo "      - checking it runs only in staging and prod"
for env in staging prod; do
  grep -qw "$env" "$APP/ENVIRONMENTS" || fail "ENVIRONMENTS must allow $env"
done
for env in local demo dev; do
  if grep -qw "$env" "$APP/ENVIRONMENTS"; then
    fail "inbuxa-admin must not run in $env"
  fi
done
available() { # <env>
  (TALOS_CLOUD_ENV="$1" bash -c '. src/scripts/app-applies.sh && app_applies inbuxa-admin') </dev/null
}
for env in local demo; do
  if available "$env"; then
    fail "inbuxa-admin must not be applied in $env"
  fi
done
for env in staging prod; do
  available "$env" || fail "inbuxa-admin must be applied in $env"
done

echo "      - checking the derived image pins its upstream by digest"
grep -Eq '^FROM registry\.coffeylabs\.org/inbuxa/inbuxa-admin:27\.1-rc\.32@sha256:[0-9a-f]{64}$' "$APP/Dockerfile" ||
  fail "the Dockerfile must pin the upstream tag and digest"
grep -Fq 'docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32' "$APP/k8s/inbuxa-admin.yaml" ||
  fail "the Deployment must run the module's derived image"
grep -Fq 'docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32' "$APP/scripts/build-image.sh" ||
  fail "the build must tag the reference the Deployment renders"

echo "      - checking the build script regenerates the derived inputs"
grep -Fq 'src/design-system/build.mjs --out' "$APP/scripts/build-image.sh" ||
  fail "the token sheet must be generated from the design system"
grep -Fq 'src/design-system/js/talos-cloud-theme-cookie.js' "$APP/scripts/build-image.sh" ||
  fail "the shared cookie reader must be copied into the build"
grep -Fq 'app/talos-cloud-theme-sync.js' "$APP/scripts/build-image.sh" ||
  fail "the console sync must be appended to the reader"
grep -Fq 'src/design-system/assets/brand' "$APP/scripts/build-image.sh" ||
  fail "the brand assets must come from the design system"
grep -Fq -- '--no-import)' "$APP/scripts/build-image.sh" ||
  fail "the build script must accept --no-import for remote builds"
grep -Fq 'k3d image import' "$APP/scripts/build-image.sh" ||
  fail "a local build must import the image into k3d"
grep -Fq 'rollout restart deployment/inbuxa-admin' "$APP/scripts/build-image.sh" ||
  fail "a local rebuild must roll the deployment"

echo "      - checking the generated build directory is ignored"
git check-ignore -q "$APP/build/talos-cloud-tokens.css" ||
  fail "the generated token sheet must be gitignored"
git check-ignore -q "$APP/build/talos-cloud-theme.js" ||
  fail "the generated theme script must be gitignored"

echo "      - checking the README carries the pre-SSO sign-in path"
grep -Fq 'admin@<domain>' "$APP/README.md" ||
  fail "the README must name the seeded Inbuxa administrator credential"
grep -Fqi "Inbuxa's own OAuth" "$APP/README.md" ||
  fail "the README must say the console uses Inbuxa's own OAuth until cutover"
grep -Fqi 'SSO cutover' "$APP/README.md" ||
  fail "the README must note the later SSO cutover"

echo "      - checking the README documents the cutover flag"
grep -Fq 'INBUXA_ADMIN_AUTH_MODE' "$APP/README.md" &&
  grep -Fq 'keycloak' "$APP/README.md" ||
  fail "the README must document the INBUXA_ADMIN_AUTH_MODE cutover flag"
grep -Fq 'KEYCLOAK_ISSUER' "$APP/README.md" &&
  grep -Fq 'INBUXA_PUBLIC_URL' "$APP/README.md" ||
  fail "the README must document the environment-driven sign-in settings"

echo "    - inbuxa-admin scaffold is valid"
