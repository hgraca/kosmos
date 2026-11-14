#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WEBSITE SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating website scaffold configuration"

ROOT="src/apps/website"

for path in \
  "$ROOT/Dockerfile" \
  "$ROOT/README.md" \
  "$ROOT/site/package.json" \
  "$ROOT/site/package-lock.json" \
  "$ROOT/site/astro.config.mjs" \
  "$ROOT/site/src/pages/index.astro" \
  "$ROOT/site/public/admin/index.html" \
  "$ROOT/site/public/admin/config.yml" \
  "$ROOT/scripts/build-image.sh" \
  "$ROOT/k8s/website.yaml" \
  "$ROOT/k8s/ingress.yaml" \
  "$ROOT/k8s/network-policy.yaml"; do
  if [ ! -e "$path" ]; then
    fail "Missing required website path: $path"
  fi
done

echo "      - checking the image build script is executable"
if [ ! -x "$ROOT/scripts/build-image.sh" ]; then
  fail "$ROOT/scripts/build-image.sh must be executable"
fi

echo "      - checking the build script imports into the cluster"
if ! grep -Fq 'k3d image import' "$ROOT/scripts/build-image.sh"; then
  fail "build-image.sh must import the image into the k3d cluster — there is no registry"
fi

echo "      - checking the CMS points at the platform's forge"
if ! grep -Fq 'name: forgejo' "$ROOT/site/public/admin/config.yml"; then
  fail "Decap must use the forgejo backend"
fi
if ! grep -Fq 'forgejo.kosmos.local' "$ROOT/site/public/admin/config.yml"; then
  fail "Decap must point at the platform's Forgejo"
fi

echo "    - website scaffold configuration is valid"
