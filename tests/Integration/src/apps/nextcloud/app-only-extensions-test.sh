#!/usr/bin/env bash
# shellcheck disable=SC2016  # Dockerfile and seed variables are matched literally

set -euo pipefail

fail() {
  echo "NEXTCLOUD APP-ONLY EXTENSIONS TEST FAILED: $1" >&2
  exit 1
}

csort() {
  LC_ALL=C sort "$@"
}

echo "    - validating the app-only Nextcloud extensions"

DOCKERFILE="src/apps/nextcloud/Dockerfile"
CHART="src/apps/nextcloud/k8s/helmchart.yaml"
SEED="src/apps/nextcloud/scripts/seed.sh"
README="src/apps/nextcloud/README.md"

EXPECTED_EXTENSIONS="announcementcenter appointments collectives cospend deck external forms music news notes passwords polls tables tasks unroundedcorners"
EXPECTED_EXTENSIONS_LINES="$(tr ' ' '\n' <<<"$EXPECTED_EXTENSIONS")"

echo "      - checking the image pins every app with a version and a checksum"
pins="$(grep -oE '[a-z0-9_]+-v[0-9]+\.[0-9]+\.[0-9]+' "$DOCKERFILE" | csort -u)"
[ -n "$pins" ] || fail "the Dockerfile pins no apps"
pins_names="$(sed -E 's/-v[0-9]+\.[0-9]+\.[0-9]+$//' <<<"$pins" | csort)"
for token in $pins; do
  name="${token%-v*}"
  grep -Eq "^[[:space:]]*${name}\) .*sha=[0-9a-f]{64}" "$DOCKERFILE" ||
    fail "$name must verify its tarball against a sha256 digest"
done

echo "      - checking every release URL derives from its pinned version"
grep -Fq 'releases/download/v${app##*-v}/${app}.tar.gz' "$DOCKERFILE" ||
  fail "nextcloud-releases URLs must derive from the pinned version"
if grep -Eq 'url="[^"]*[0-9]+\.[0-9]+\.[0-9]+' "$DOCKERFILE"; then
  fail "a release URL hardcodes a version instead of using the pinned one"
fi
if grep -E '^[[:space:]]*[a-z0-9_]+\) url=' "$DOCKERFILE" | grep -Fvq '${version}'; then
  fail "every custom release URL must be built from the pinned version"
fi

echo "      - checking the app-only tier is exactly the expected set"
extensions="$(comm -23 <(printf '%s\n' "$pins_names") <(printf '%s\n' calendar contacts eurooffice mail user_oidc user_migration groupfolders files_accesscontrol previewgenerator maps drawio memories fulltextsearch files_fulltextsearch fulltextsearch_pgsql libresign whiteboard spreed | csort))"
[ "$extensions" = "$EXPECTED_EXTENSIONS_LINES" ] ||
  fail "the app-only extension set changed: expected $(tr '\n' ' ' <<<"$EXPECTED_EXTENSIONS_LINES"), found $(tr '\n' ' ' <<<"$extensions")"

if grep -Fq 'occ app:install' "$DOCKERFILE" || grep -Fq 'occ app:install' "$SEED"; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "      - checking the chart hook copies exactly the baked apps"
hook_loop="$(awk '/before-starting:/,/extraEnv:/' "$CHART" | grep -E '^[[:space:]]*for app in ' || true)"
[ -n "$hook_loop" ] || fail "the before-starting hook must copy the baked-in apps"
hook_list="$(sed -E 's/^[[:space:]]*for app in (.*); do[[:space:]]*$/\1/' <<<"$hook_loop")"
hook_names="$(tr ' ' '\n' <<<"$hook_list" | tr -d '"' | sed '/^$/d' | csort)"
[ "$hook_names" = "$pins_names" ] ||
  fail "the before-starting hook must copy exactly the apps the image pins"

echo "      - checking the seed enables exactly the pinned apps plus the platform extras"
seed_loop="$(grep -E '^[[:space:]]*for app in .*\$THEME_APP.*; do$' "$SEED" || true)"
[ -n "$seed_loop" ] || fail "the seed must enable the baked-in apps"
seed_list="$(sed -E 's/^[[:space:]]*for app in (.*); do[[:space:]]*$/\1/' <<<"$seed_loop")"
seed_names="$(tr ' ' '\n' <<<"$seed_list" | tr -d '"' | sed '/^$/d' | csort)"
expected_seed="$( { printf '%s\n' "$pins_names"; printf '%s\n' files_external workflowengine '$THEME_APP'; } | csort )"
[ "$seed_names" = "$expected_seed" ] ||
  fail "the seed must enable exactly the pinned apps plus files_external, workflowengine and the theme"

echo "      - checking the README table pins each extension to its version"
for app in $EXPECTED_EXTENSIONS; do
  row="$(grep -m1 -E "^[|] \`${app}\` +[|]" "$README" || true)"
  [ -n "$row" ] || fail "README.md has no Extensions row for $app"
  readme_version="$(awk -F'|' '{ gsub(/^ +| +$/, "", $3); print $3 }' <<<"$row")"
  pin="$(grep -m1 -oE "${app}-v[0-9]+\.[0-9]+\.[0-9]+" "$DOCKERFILE")"
  [ "$readme_version" = "${pin##*-v}" ] ||
    fail "README lists $app as $readme_version but the image pins ${pin##*-v}"
done

echo "    - the app-only Nextcloud extensions are valid"
