#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD OFFICE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the drive's office wiring"

echo "      - checking the connector ships inside the image, pinned"
DOCKERFILE="src/apps/nextcloud/Dockerfile"
[ -f "$DOCKERFILE" ] || fail "missing $DOCKERFILE"
docker_loop="$(grep -E '^[[:space:]]*for app in .*eurooffice-v[0-9]' "$DOCKERFILE")" ||
  fail "the connector must be unpacked from its release inside the image"
grep -Eq 'eurooffice-v[0-9]+\.[0-9]+\.[0-9]+( |;)' <<<"$docker_loop" ||
  fail "the connector's release must be an exact version, not a prefix"
grep -Fq 'nextcloud-releases/' "$DOCKERFILE" || fail "the tarball comes from the release repository"
echo "      - checking the connector is not installed from the app store"
if grep -Fq 'occ app:install' "$DOCKERFILE" || grep -Fq 'occ app:install' src/apps/nextcloud/scripts/seed.sh; then
  fail "installing at run time would reach the app store from a sovereignty-first platform"
fi

echo "      - checking the instance is given the connector it carries"
HOOK="src/apps/nextcloud/k8s/helmchart.yaml"
grep -Fq 'custom_apps/talos_cloud_theme' "$HOOK" || fail "the theme app is copied the same way"
awk '/before-starting:/,/extraEnv:/' "$HOOK" | grep -Fq 'eurooffice' ||
  fail "the entrypoint syncs apps on install only, so a later one never arrives without the hook"

echo "      - checking the drive trusts the name the server calls it by"
# The document server fetches documents from the Service, so its Host header is
# `nextcloud`. An untrusted host is a 400, which surfaces in the editor as a
# failed download rather than as a domain problem.
grep -Fq "trusted_domains' => array (0 => 'cloud.talos-cloud.local', 1 => 'nextcloud')" "$HOOK" ||
  fail "the Service name must be trusted, or the office cannot fetch a document"

echo "      - checking the seed enables the connector and points it at the server"
SEED="src/apps/nextcloud/scripts/seed.sh"
[ -x "$SEED" ] || fail "missing $SEED"
grep -Fq 'eurooffice' "$SEED" || fail "the connector must be enabled by the seed"
for key in DocumentServerUrl DocumentServerInternalUrl StorageUrl jwt_secret; do
  grep -Fq "$key" "$SEED" || fail "the connector needs $key"
done
grep -Fq 'eurooffice jwt_header --value=Authorization' "$SEED" ||
  fail "both sides must name the header the JWT travels in"
grep -Fq 'https://office.${PLATFORM_DOMAIN}' "$SEED" ||
  fail "the browser-facing address is the platform's hostname"
grep -Fq 'http://euro-office' "$SEED" ||
  fail "server-to-server calls stay on the cluster network"
grep -Fq 'http://nextcloud:8080' "$SEED" ||
  fail "the document server fetches files over the Service, not back through Traefik"
grep -Fq 'euro-office-credentials' "$SEED" ||
  fail "both processes must read the same secret"
grep -Fq 'jwt-secret' "$SEED" || fail "the secret key has one name on both sides"
grep -Fq -- '--sensitive' "$SEED" ||
  fail "the JWT secret must not be handed out by config:list or the support report"

echo "      - checking the seed proves the connection instead of assuming it"
grep -Fq 'eurooffice:documentserver --check' "$SEED" ||
  fail "a configured address is not a working editor; the check exercises the whole chain"

echo "      - checking the two pods can reach each other"
POLICY="src/apps/nextcloud/k8s/network-policy.yaml"
grep -Fq 'app.kubernetes.io/name: euro-office' "$POLICY" ||
  fail "the drive must reach the server it checks, and the server must reach the drive"

echo "    - the drive's office wiring is valid"
