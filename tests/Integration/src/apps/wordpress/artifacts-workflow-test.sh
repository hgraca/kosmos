#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WORDPRESS ARTIFACTS WORKFLOW TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating wordpress artifacts workflow"

echo "      - checking make targets for artifact management"
if ! grep -q "^artifacts:" Makefile; then
  fail "Missing artifacts make target"
fi
if ! grep -q "^refresh-artifacts:" Makefile; then
  fail "Missing refresh-artifacts make target"
fi

echo "      - checking wordpress refresh script presence"
if [ ! -x "src/apps/wordpress/scripts/refresh-artifacts.sh" ]; then
  fail "Missing executable refresh script at src/apps/wordpress/scripts/refresh-artifacts.sh"
fi

echo "      - checking seed script uses local artifacts"
if ! grep -q "FORCE=0 src/apps/wordpress/scripts/refresh-artifacts.sh" src/apps/wordpress/scripts/seed.sh; then
  fail "WordPress seed does not ensure local artifacts"
fi
if ! grep -q "cp \"src/apps/wordpress/artifacts\" \"\$pod_name:/tmp/kosmos-seed/artifacts\"" src/apps/wordpress/scripts/seed.sh; then
  fail "WordPress seed does not copy artifacts into pod"
fi

echo "      - checking wordpress bootstrap does not download managed artifacts at runtime"
if grep -q "download_url(" src/apps/wordpress/bootstrap/seed-wordpress.php; then
  fail "WordPress bootstrap still downloads artifacts at runtime"
fi
if grep -q "downloads.wordpress.org" src/apps/wordpress/bootstrap/seed-wordpress.php; then
  fail "WordPress bootstrap still references remote artifact URLs"
fi
if ! grep -q "const ARTIFACTS_DIR = '/tmp/kosmos-seed/artifacts';" src/apps/wordpress/bootstrap/seed-wordpress.php; then
  fail "WordPress bootstrap is not configured to read local artifact directory"
fi

echo "    - wordpress artifacts workflow is valid"
