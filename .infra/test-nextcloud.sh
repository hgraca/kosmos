#!/usr/bin/env bash
set -euo pipefail

if [ -z "${NEXTCLOUD_ADMIN_USER:-}" ] || [ -z "${NEXTCLOUD_ADMIN_PASSWORD:-}" ]; then
  echo "ERROR: NEXTCLOUD_ADMIN_USER/NEXTCLOUD_ADMIN_PASSWORD are required"
  exit 1
fi

for i in $(seq 1 30); do
  status_json=$(curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 "https://nextcloud.kosmos.local/status.php" || true)
  if printf '%s' "${status_json}" | grep -q '"installed":true'; then
    break
  fi

  if [ "${i}" -eq 30 ]; then
    echo "ERROR: Nextcloud is not installed after waiting."
    exit 1
  fi
  sleep 2
done

auth_header=$(printf '%s' "${NEXTCLOUD_ADMIN_USER}:${NEXTCLOUD_ADMIN_PASSWORD}" | base64 -w 0)
code=$(curl --silent --show-error --output /tmp/nextcloud-user.json --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 -H "Authorization: Basic ${auth_header}" -H "OCS-APIRequest: true" "https://nextcloud.kosmos.local/ocs/v2.php/cloud/user?format=json")
if [ "${code}" -ne 200 ]; then
  echo "ERROR: Nextcloud admin login check failed with HTTP ${code}"
  exit 1
fi

if ! grep -q "\"id\":\"${NEXTCLOUD_ADMIN_USER}\"" /tmp/nextcloud-user.json; then
  echo "ERROR: Nextcloud admin user response did not match expected id."
  exit 1
fi

if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T app php occ config:system:get overwriteprotocol | grep -qx "https"; then
  echo "ERROR: Nextcloud overwriteprotocol is not configured as https."
  exit 1
fi

if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T app php occ config:system:get trusted_proxies 0 | grep -qx "web"; then
  echo "ERROR: Nextcloud trusted_proxies does not include expected proxy 'web'."
  exit 1
fi

if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T app php occ config:system:get memcache.locking | grep -Fxq '\OC\Memcache\Redis'; then
  echo "ERROR: Nextcloud memcache.locking is not configured to Redis."
  exit 1
fi

dashboard_code=$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 "https://nextcloud.kosmos.local/apps/dashboard/")
if [ "${dashboard_code}" -eq 403 ]; then
  echo "ERROR: Nextcloud route /apps/dashboard/ returned 403 (post-SSO redirect target is broken)."
  exit 1
fi

echo "OK: Nextcloud installed and admin authentication succeeded."
