#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "SMTP4DEV SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating smtp4dev scaffold and its environment scope"

ROOT="src/apps/smtp4dev"

for path in \
  "$ROOT/README.md" \
  "$ROOT/ENVIRONMENTS" \
  "$ROOT/Dockerfile" \
  "$ROOT/scripts/build-image.sh" \
  "$ROOT/app/talos-cloud-theme.css" \
  "src/design-system/js/talos-cloud-theme-cookie.js" \
  "$ROOT/k8s/smtp4dev.yaml" \
  "$ROOT/k8s/ingress.yaml" \
  "$ROOT/k8s/network-policy.yaml"; do
  if [ ! -e "$path" ]; then
    fail "Missing required smtp4dev path: $path"
  fi
done
[ -x "$ROOT/scripts/build-image.sh" ] || fail "$ROOT/scripts/build-image.sh must be executable"

echo "      - checking smtp4dev reaches one developer's cluster only"
# An unauthenticated inbox may not sit on anything shared, and staging is where a
# credential stops being disposable. The realm's mail transport derives from this
# same file, so the deployment and the identity provider cannot drift apart.
if ! grep -qw "local" "$ROOT/ENVIRONMENTS"; then
  fail "ENVIRONMENTS must allow local"
fi
for env in staging prod dev; do
  if grep -qw "$env" "$ROOT/ENVIRONMENTS"; then
    fail "smtp4dev must not be applied to $env"
  fi
done

echo "      - checking the GitOps tree honours ENVIRONMENTS"
if [ ! -f "src/scripts/app-applies.sh" ]; then
  fail "the shared rule lives in src/scripts/app-applies.sh"
fi
if [ ! -d gitops/local/manifests/talos-cloud/smtp4dev ]; then
  fail "the local GitOps tree must carry smtp4dev (local admits it)"
fi
if [ -d gitops/demo/manifests/talos-cloud/smtp4dev ]; then
  fail "the demo overlay tree must omit smtp4dev (ENVIRONMENTS is local only)"
fi
if ! grep -Fq 'TALOS_CLOUD_ENV' Makefile; then
  fail "the Makefile must define TALOS_CLOUD_ENV"
fi
grep -Fq 'smtp4dev_available()' src/scripts/app-applies.sh ||
  fail "the shared rule must name smtp4dev_available"

echo "      - checking the image is pinned and built from a pinned upstream"
grep -Fq 'image: docker.io/library/talos-cloud-smtp4dev:' "$ROOT/k8s/smtp4dev.yaml" ||
  fail "smtp4dev must run the module's derived image"
grep -Eq '^FROM rnwood/smtp4dev:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}$' "$ROOT/Dockerfile" ||
  fail "the Dockerfile must pin the upstream image tag and digest"
grep -Fq 'docker.io/library/talos-cloud-smtp4dev:3.16.1' "$ROOT/scripts/build-image.sh" ||
  fail "the build must tag the reference the Deployment renders"
grep -Fq 'src/design-system/build.mjs' "$ROOT/scripts/build-image.sh" ||
  fail "the theme's token sheet must be generated from the design system"
grep -Fq 'src/design-system/js/talos-cloud-theme-cookie.js' "$ROOT/scripts/build-image.sh" ||
  fail "the shared cookie reader must be copied into the build by build-image.sh"

echo "      - checking the generated assets are not committed"
for generated in "$ROOT/build/talos-cloud-tokens.css" "$ROOT/build/talos-cloud-theme.js"; do
  git check-ignore -q "$generated" || fail "$generated is generated and must be ignored"
done

echo "    - smtp4dev scaffold is valid"
