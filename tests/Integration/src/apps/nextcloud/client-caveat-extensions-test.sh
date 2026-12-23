#!/usr/bin/env bash
# shellcheck disable=SC2016  # Dockerfile and seed variables are matched literally

set -euo pipefail

fail() {
  echo "NEXTCLOUD CLIENT CAVEAT EXTENSIONS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Nextcloud extensions with client/config caveats"

DOCKERFILE="src/apps/nextcloud/Dockerfile"
CHART="src/apps/nextcloud/k8s/helmchart.yaml"
SEED="src/apps/nextcloud/scripts/seed.sh"
README="src/apps/nextcloud/README.md"

for file in "$DOCKERFILE" "$CHART" "$SEED" "$README"; do
  [ -f "$file" ] || fail "missing $file"
done

echo "      - checking the two extensions are baked in from pinned releases"
grep -Fq 'maps-v1.8.0' "$DOCKERFILE" ||
  fail "the image must pin Maps v1.8.0 from nextcloud-releases"
grep -Eq '^[[:space:]]*maps\) sha=[0-9a-f]{64}' "$DOCKERFILE" ||
  fail "Maps must verify its tarball against a sha256 digest"

grep -Fq 'drawio-v4.3.11' "$DOCKERFILE" ||
  fail "the image must pin Diagramming (drawio) v4.3.11 from its own release"
grep -Eq '^[[:space:]]*drawio\) url="[^"]*\$\{version\}[^"]*"; sha=[0-9a-f]{64}' "$DOCKERFILE" ||
  fail "Diagramming must build its URL from the pinned version and verify a sha256"
if grep -rEq 'app:install' src/apps/nextcloud; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "      - checking the applications reach an existing instance"
hook="$(awk '/before-starting:/,/extraEnv:/' "$CHART")"
[ -n "$hook" ] || fail "the chart is missing the before-starting hook"
hook_loop="$(grep -E '^[[:space:]]*for app in ' <<<"$hook" || true)"
for app in maps drawio; do
  grep -Eq "for app in .*${app}" <<<"$hook_loop" ||
    fail "the before-starting hook must copy ${app} onto the instance"
done

echo "      - checking the seed enables both extensions"
app_seed_loop="$(grep -E '^for app in .*user_oidc' "$SEED")" ||
  fail "the seed must enable the platform's apps"
for app in maps drawio; do
  grep -Eq "for app in .*${app}" <<<"$app_seed_loop" ||
    fail "the seed must enable ${app} on every apply"
done

echo "      - checking Maps routes through the self-hosted OSRM engines"
grep -Fq 'MAPS_ROUTING="https://routing.${PLATFORM_DOMAIN}/route/v1"' "$SEED" ||
  fail "Maps must point at the self-hosted routing base URL"
grep -Fq 'for key in osrmCarURL osrmBikeURL osrmFootURL; do' "$SEED" ||
  fail "all three routing profiles must be configured"
grep -Fq 'occ config:app:set maps "$key" --value="$MAPS_ROUTING"' "$SEED" ||
  fail "the routing URLs must carry the shared base"
grep -Fq 'occ config:app:set maps osrmDEMO --value=0' "$SEED" ||
  fail "the public OSRM demo server must be disabled"
grep -Fq 'occ config:app:set maps maplibreStreetStyleURL --value=""' "$SEED" ||
  fail "the inert MapLibre style setting must be pinned empty"

echo "      - checking Diagramming points at the self-hosted editor, offline"
grep -Fq 'occ config:app:set drawio DrawioUrl --value="https://drawio.${PLATFORM_DOMAIN}"' "$SEED" ||
  fail "Diagramming must frame the self-hosted editor"
grep -Fq 'occ config:app:set drawio DrawioOffline --value=yes' "$SEED" ||
  fail "Diagramming's editor must be pinned offline"
grep -Fq 'host: drawio.${PLATFORM_DOMAIN}' src/apps/drawio/k8s/ingress.yaml ||
  fail "Diagramming's configured URL must match the drawio ingress host"
grep -Fq 'host: routing.${PLATFORM_DOMAIN}' src/apps/maps-routing/k8s/ingress.yaml ||
  fail "Maps' routing URL must match the maps-routing ingress host"

echo "      - checking the README documents both and their caveats"
for pin in maps:1.8.0 drawio:4.3.11; do
  app="${pin%%:*}"
  version="${pin##*:}"
  row="$(grep -m1 -E "^[|] \`${app}\` +[|]" "$README" || true)"
  [ -n "$row" ] || fail "README.md has no Extensions row for $app"
  readme_version="$(awk -F'|' '{ gsub(/^ +| +$/, "", $3); print $3 }' <<<"$row")"
  [ "$readme_version" = "$version" ] ||
    fail "README lists $app as $readme_version but the table must carry $version"
done
grep -Fq 'nominatim.openstreetmap.org' "$README" ||
  fail "README must document that address search stays external"
grep -Fq '864b2a63' "$README" ||
  fail "README must document why the MapLibre style setting is left empty"
grep -Fq 'DrawioOffline=yes' "$README" ||
  fail "README must document the editor's offline mode"

echo "    - Nextcloud client/config caveat extensions are valid"
