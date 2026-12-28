#!/usr/bin/env bash
# shellcheck disable=SC2016  # seed and Dockerfile variables are matched literally

set -euo pipefail

fail() {
  echo "NEXTCLOUD EXTENSIONS EXTRA SERVICES TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Nextcloud extensions that need extra binaries or services"

DOCKERFILE="src/apps/nextcloud/Dockerfile"
CHART="src/apps/nextcloud/k8s/helmchart.yaml"
SEED="src/apps/nextcloud/scripts/seed.sh"
README="src/apps/nextcloud/README.md"

for file in "$DOCKERFILE" "$CHART" "$SEED" "$README"; do
  [ -f "$file" ] || fail "missing $file"
done

echo "      - checking the seven extensions are baked in from pinned releases"
pins="$(grep -oE '[a-z0-9_]+-v[0-9]+\.[0-9]+\.[0-9]+' "$DOCKERFILE")"
for app in \
  memories-v11.1.5 fulltextsearch-v35.0.1 files_fulltextsearch-v35.0.2 \
  fulltextsearch_pgsql-v1.8.1 libresign-v15.0.12 whiteboard-v2.1.3 spreed-v25.0.9; do
  grep -Fxq "$app" <<<"$pins" ||
    fail "the image must pin ${app}, the Nextcloud 35 release"
  name="${app%-v*}"
  grep -Eq "^[[:space:]]*${name}\) .*sha=[0-9a-f]{64}" "$DOCKERFILE" ||
    fail "the image must verify ${name} against its sha256 digest"
done
if grep -rEq 'app:install' src/apps/nextcloud; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "      - checking the runtime binaries are installed in the image"
install_block="$(sed -n '/apt-get install -y --no-install-recommends/,/;/p' "$DOCKERFILE" | head -5)"
for pkg in ffmpeg libimage-exiftool-perl poppler-utils catdoc; do
  grep -qw -- "$pkg" <<<"$install_block" ||
    fail "the image must install $pkg for Memories, full text search and LibreSign"
done

echo "      - checking LibreSign's helper binaries are the exact pinned releases"
for needle in \
  'jdk-21.0.8%2B9' \
  'OpenJDK21U-jre_x64_linux_hotspot_21.0.8_9.tar.gz' \
  '968c283e104059dae86ea1d670672a80170f27a39529d815843ec9c1f0fa2a03' \
  'v3.3.3/pdftk-all.jar' \
  'a694d49bd03e1edd4c23b3ba808bc221eb8a8ccfe7bfd2a0a884b2b2fb425188' \
  'JSignPdf_3_1_0/jsignpdf-3.1.0-minimal.zip' \
  'd1b4b1b2a40c5617b009b40b427047ad77b41e6d3ea367f84ea34035cd35263d' \
  '/usr/share/talos-cloud/libresign/x86_64'; do
  grep -Fq -- "$needle" "$DOCKERFILE" ||
    fail "the image must carry LibreSign's pinned helper binaries ($needle)"
done

echo "      - checking the applications reach an existing instance"
hook="$(awk '/before-starting:/,/extraEnv:/' "$CHART")"
[ -n "$hook" ] || fail "the chart is missing the before-starting hook"
for app in memories fulltextsearch files_fulltextsearch fulltextsearch_pgsql libresign whiteboard spreed; do
  grep -Eq "for app in .*${app}" <<<"$hook" ||
    fail "the before-starting hook must copy ${app} onto the instance"
done

echo "      - checking the seed enables every extension"
app_seed_loop="$(grep -E '^for app in .*user_oidc' "$SEED")" ||
  fail "the seed must enable the platform's apps"
for app in memories fulltextsearch files_fulltextsearch fulltextsearch_pgsql libresign whiteboard spreed; do
  grep -Eq "for app in .*${app}" <<<"$app_seed_loop" ||
    fail "the seed must enable ${app} on every apply"
done

echo "      - checking full text search selects the PostgreSQL platform and indexes files"
grep -Fq "occ fulltextsearch:configure '{\"search_platform\":\"OCA\\\\FullTextSearch_PgSql\\\\Platform\\\\PostgreSQLPlatform\"}'" "$SEED" ||
  fail "the seed must select the PostgreSQL full text search platform"
grep -Fq "occ fulltextsearch_pgsql:configure '{\"language\":\"english\"}'" "$SEED" ||
  fail "the seed must pin the PostgreSQL platform language"
grep -Fq "occ files_fulltextsearch:configure '{\"files_external\":1,\"files_group_folders\":true}'" "$SEED" ||
  fail "the files provider must index the member's external drive and group folders"
if grep -Fq 'fulltextsearch:index' "$SEED"; then
  fail "the seed must not run a mass full text index; the cron sidecar keeps it current"
fi

echo "      - checking Memories uses the cron sidecar, not a seed-time mass index"
if grep -Fq 'memories:index' "$SEED"; then
  fail "the seed must not index every photo; the cron sidecar indexes them"
fi

echo "      - checking LibreSign uses the pinned binaries and a seed-generated CA"
for cfg in \
  'occ config:app:set libresign java_path --value=/usr/share/talos-cloud/libresign/x86_64/linux/java/jdk-21.0.8+9-jre/bin/java' \
  'occ config:app:set libresign pdftk_path --value=/usr/share/talos-cloud/libresign/x86_64/pdftk/pdftk.jar' \
  'occ config:app:set libresign jsignpdf_path --value=/usr/share/talos-cloud/libresign/x86_64/jsignpdf/jsignpdf-3.1.0'; do
  grep -Fq -- "$cfg" "$SEED" || fail "the seed must configure LibreSign's pinned binary: $cfg"
done
grep -Fq 'occ libresign:configure:openssl --cn="Talos Cloud LibreSign Root CA"' "$SEED" ||
  fail "the seed must generate the LibreSign signing root certificate"
grep -Fq 'occ config:app:get libresign rootCert' "$SEED" ||
  fail "the root certificate must be generated only while it is missing, never regenerated on every apply"
if grep -rEq 'libresign:install' src/apps/nextcloud/scripts src/apps/nextcloud/Dockerfile; then
  fail "LibreSign binaries are baked in; nothing may download them at apply time"
fi
if grep -Fq 'libresign:configure:cfssl' "$SEED"; then
  fail "the signing CA uses the OpenSSL engine; cfssl is not needed"
fi
for var in LANG LC_ALL; do
  grep -A1 "name: ${var}$" "$CHART" | grep -Fq 'value: C.UTF-8' ||
    fail "the drive needs ${var}=C.UTF-8 for LibreSign's Java signer"
done

echo "      - checking the extra-service wiring is gated on the credentials existing"
# staging and prod render the demo overlay set, which deploys none of these
# servers; the seed must skip each block instead of failing on a missing secret.
for secret in whiteboard-credentials talk-credentials euro-office-credentials; do
  grep -Fq "if has_secret ${secret}; then" "$SEED" ||
    fail "the seed must configure ${secret} only when its app's secret exists"
done
grep -Fq 'has_secret() {' "$SEED" ||
  fail "the seed must define has_secret for the extra-service gates"

echo "      - checking Whiteboard is pointed at its collaboration server"
grep -Fq 'secret whiteboard-credentials' "$SEED" && grep -Fq '.data.jwt-secret' "$SEED" ||
  fail "the seed must read the shared Whiteboard JWT secret"
grep -Fq 'occ config:app:set whiteboard collabBackendUrl --value="https://whiteboard.${PLATFORM_DOMAIN}"' "$SEED" ||
  fail "the Whiteboard app must point at the collaboration server"
grep -Fq 'occ config:app:set whiteboard jwt_secret_key --value="$whiteboard_jwt" --sensitive' "$SEED" ||
  fail "the Whiteboard JWT secret must reach the app marked sensitive"

echo "      - checking Talk is pointed at the signaling server, TURN and an own STUN server"
grep -Fq 'TALK_SIGNALING_URL="wss://signaling.${PLATFORM_DOMAIN}"' "$SEED" ||
  fail "the seed must configure the signaling server URL"
grep -Fq 'TALK_TURN_SERVER="signaling.${PLATFORM_DOMAIN}:3478"' "$SEED" ||
  fail "the seed must configure the TURN server address"
grep -Fq 'secret talk-credentials' "$SEED" &&
  grep -Fq '.data.signaling-secret' "$SEED" &&
  grep -Fq '.data.turn-secret' "$SEED" ||
  fail "the seed must read the Talk signaling and TURN secrets"
grep -Fq '(.servers // []) | map(.server)) == [$server]' "$SEED" ||
  fail "the seed must require exactly one signaling server"
grep -Fq 'occ talk:signaling:delete "$server"' "$SEED" ||
  fail "the seed must remove every stale signaling server before adding ours"
grep -Fq 'occ talk:signaling:add "$TALK_SIGNALING_URL" "$talk_signaling_secret"' "$SEED" ||
  fail "the seed must add the Talk signaling server"
grep -Fq 'occ talk:turn:delete "$schemes" "$server" "$protocols"' "$SEED" ||
  fail "the seed must remove every stale TURN entry before adding ours"
grep -Fq 'occ talk:turn:add turn "$TALK_TURN_SERVER" udp --secret="$talk_turn_secret"' "$SEED" ||
  fail "the seed must add the Talk TURN server over UDP"
grep -Fq 'occ talk:stun:delete "$server"' "$SEED" ||
  fail "the seed must remove every stale STUN entry before adding ours"
grep -Fq 'occ talk:stun:add "$TALK_TURN_SERVER"' "$SEED" ||
  fail "the seed must add the platform's own STUN server"
if grep -Fq 'talk:stun:add stun.nextcloud.com' "$SEED"; then
  fail "the platform must not point Talk at an external STUN server"
fi

echo "      - checking the README table pins each extension to its version"
for app in memories fulltextsearch files_fulltextsearch fulltextsearch_pgsql libresign whiteboard spreed; do
  row="$(grep -m1 -E "^[|] \`${app}\` +[|]" "$README" || true)"
  [ -n "$row" ] || fail "README.md has no extra-services Extensions row for $app"
  readme_version="$(awk -F'|' '{ gsub(/^ +| +$/, "", $3); print $3 }' <<<"$row")"
  pin="$(grep -m1 -oE "[[:space:]]${app}-v[0-9]+\.[0-9]+\.[0-9]+" "$DOCKERFILE" | tr -d '[:space:]')"
  [ "$readme_version" = "${pin##*-v}" ] ||
    fail "README lists $app as $readme_version but the image pins ${pin##*-v}"
done
for needle in whiteboard.talos-cloud.local signaling.talos-cloud.local '/usr/share/talos-cloud/libresign'; do
  grep -Fq -- "$needle" "$README" ||
    fail "README.md must document $needle"
done

echo "      - checking the operator is told where the new surfaces are"
grep -Fq 'https://whiteboard.%s' src/scripts/show-credentials.sh ||
  fail "make creds lists every surface; the Whiteboard server is one"
grep -Fq 'wss://signaling.%s' src/scripts/show-credentials.sh ||
  fail "make creds lists every surface; the Talk signaling server is one"

echo "    - Nextcloud extensions extra services are valid"
