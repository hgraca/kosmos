#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the nextcloud chart values"

CHART="src/apps/nextcloud/k8s/helmchart.yaml"
[ -f "$CHART" ] || fail "missing $CHART"
chart="$(cat "$CHART")"

echo "      - checking the chart is pinned and lands in the app namespace"
grep -Eq 'chart: https://[^ ]+\.tgz' <<<"$chart" || fail "the chart must be pinned by a direct .tgz URL"
grep -Fq 'targetNamespace: talos-cloud' <<<"$chart" || fail "the chart must deploy into talos-cloud"
grep -Fq 'fullnameOverride: nextcloud' <<<"$chart" || fail "the workload and its secrets are addressed by fixed names"

echo "      - checking the shared services are reused, not redeployed"
grep -A2 'internalDatabase:' <<<"$chart" | grep -Fq 'enabled: false' || fail "the chart's own database must stay off"
grep -A1 'mariadb:' <<<"$chart" | grep -Fq 'enabled: false' || fail "the chart's MariaDB subchart must stay off"
grep -A1 'redis:' <<<"$chart" | grep -Fq 'enabled: false' || fail "the chart's Redis subchart must stay off"
grep -Fq 'enabled: true' <<<"$chart" || fail "external services must be enabled explicitly"
grep -Fq 'type: postgresql' <<<"$chart" || fail "the drive must use the shared PostgreSQL"
grep -Fq 'secretName: nextcloud-db-credentials' <<<"$chart" || fail "database credentials come from their Secret"

echo "      - checking the cache and the sessions are Valkey"
for env in REDIS_HOST REDIS_HOST_PORT REDIS_HOST_PASSWORD; do
  grep -Fq "name: $env" <<<"$chart" || fail "the cache needs $env"
done
grep -Fq 'name: nextcloud-valkey-credentials' <<<"$chart" || fail "the cache credentials come from the valkey app's own Secret"
# The image writes the session ini itself from these four variables, with the
# locking settings the handler needs. Writing a second one here is what breaks
# it: it is scanned later, and without the ACL user it authenticates as
# `default`, which the ACL refuses.
for env in REDIS_HOST REDIS_HOST_PORT REDIS_HOST_USER REDIS_HOST_PASSWORD; do
  grep -Fq "name: $env" <<<"$chart" || fail "the image's session writer needs $env"
done
if grep -Fq 'session.save_handler' <<<"$chart"; then
  fail "the session ini is the image's to write; a second one shadows it"
fi

echo "      - checking the volume is claimed by the instance's own user"
grep -Fq 'name: fix-permissions' <<<"$chart" ||
  fail "a hostPath claim gets no fsGroup from kubelet, so the directories are chowned before the app starts"
grep -Fq 'chown -R 33:33 /www' <<<"$chart" || fail "the init container must chown the volume to www-data"
# kubelet creates missing subPath targets as root after init containers, so the
# init container must create the mount directories before it chowns the volume.
init_command="$(grep -E 'command:.*mkdir -p /www/' <<<"$chart" || true)"
[ -n "$init_command" ] || fail "the init container must create the subPath directories before the chown"
for dir in root html data config custom_apps tmp themes; do
  grep -Fq "/www/$dir" <<<"$init_command" ||
    fail "the init container must create /www/$dir, a subPath the app writes"
done
grep -Eq 'mkdir -p [^"]*&& chown -R 33:33 /www' <<<"$init_command" ||
  fail "the subPath directories must exist before the chown runs"

echo "      - checking first-boot init is not measured by the liveness probe"
grep -A1 'startupProbe:' <<<"$chart" | grep -Fq 'enabled: true' ||
  fail "first-boot init outlasts the liveness probe; startup must be probed separately"

echo "      - checking storage, ingress and cron"
grep -Fq 'existingClaim: nextcloud-data-pvc' <<<"$chart" || fail "the drive must use the module's own claim"
grep -A1 'ingress:' <<<"$chart" | grep -Fq 'enabled: false' || fail "the app ships its own Ingress"
grep -A1 'cronjob:' <<<"$chart" | grep -Fq 'enabled: true' || fail "background jobs are required"
grep -Fq 'type: Recreate' <<<"$chart" || fail "two instances against one data directory loses files"

echo "      - checking the image and the instance defaults"
grep -Fq 'repository: library/talos-cloud-nextcloud' <<<"$chart" || fail "the instance runs the module's own image"
grep -Fq "tag: \"35-apache\"" <<<"$chart" || fail "the image tag must be pinned"
# The build tags the image the chart asks for, byte for byte: a mismatch makes a
# fresh cluster pull from Docker Hub instead of running what was imported.
grep -Fq 'docker.io/library/talos-cloud-nextcloud:35-apache' src/apps/nextcloud/scripts/build-image.sh ||
  fail "the build must tag the reference the chart renders"
grep -Fq "default_language' => 'en_GB'" <<<"$chart" || fail "the platform speaks en_GB; Nextcloud ships no English-EU language"
grep -Fq "default_phone_region' => 'PT'" <<<"$chart" || fail "a number without a prefix needs a fallback region"
grep -Fq "'allow_local_remote_servers' => true" <<<"$chart" ||
  fail "the issuer resolves to a private address, which the SSRF guard refuses by default"
grep -Fq 'maintenance_window_start' <<<"$chart" || fail "background jobs must have a window"
grep -Fq "memcache_customprefix' => 'nextcloud'" <<<"$chart" ||
  fail "cache keys must carry the app's prefix, which is the only range its ACL grants"

echo "      - checking the mail transport is decided by the environment"
grep -A1 'mail:' <<<"$chart" | grep -Fq 'enabled: true' || fail "the transport is wired, its host comes from the Secret"
grep -Fq 'secretName: nextcloud-credentials' <<<"$chart" || fail "the admin account and the mail host live in one Secret"
grep -Fq 'TALOS_CLOUD_SMTP_PASSWORD_FILE' <<<"$chart" || fail "the sender app password must come from the seeder-owned file"
grep -Fq 'secretName: sites-mail' <<<"$chart" || fail "the sender app password lives in sites-mail"
grep -Fq 'fsGroup: 33' <<<"$chart" || fail "the secret file must be group-readable by www-data"
grep -Fq 'zz-talos-cloud-smtp.config.php' <<<"$chart" || fail "the smtp override must read the file only when readable"
if grep -Fq 'INBUXA_MAIL_DERIVATION_KEY' <<<"$chart"; then
  fail "the chart values must not carry the retired derivation key"
fi

echo "    - nextcloud chart values are valid"
