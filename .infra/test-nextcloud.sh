#!/usr/bin/env bash
set -euo pipefail

source .env

if [ -z "${NEXTCLOUD_ADMIN_USER:-}" ] || [ -z "${NEXTCLOUD_ADMIN_PASSWORD:-}" ]; then
  echo "ERROR: NEXTCLOUD_ADMIN_USER/NEXTCLOUD_ADMIN_PASSWORD are required"
  exit 1
fi

K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"
KUBECTL="docker run --rm --network host --add-host localhost2:127.0.0.1 -v ${KUBECONFIG_PATH}:/kubeconfig:ro ${K3D_IMAGE} kubectl --kubeconfig /kubeconfig"

NC_APP_POD="$(${KUBECTL} get pod -n nextcloud -l app=nextcloud,role=app -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"

ATTEMPTS=60
for i in $(seq 1 "${ATTEMPTS}"); do
  status_json=$(curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 "https://nextcloud.kosmos.local/status.php" || true)
  if printf '%s' "${status_json}" | grep -q '"installed":true'; then
    break
  fi

  if [ "${i}" -eq "${ATTEMPTS}" ]; then
    echo "ERROR: Nextcloud is not installed after waiting."
    exit 1
  fi
  sleep 2
done

auth_header=$(printf '%s' "${NEXTCLOUD_ADMIN_USER}:${NEXTCLOUD_ADMIN_PASSWORD}" | base64 -w 0)
code=$(curl --silent --show-error --output /tmp/nextcloud-user.json --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 -H "Authorization: Basic ${auth_header}" -H "OCS-APIRequest: true" "https://nextcloud.kosmos.local/ocs/v2.php/cloud/user?format=json")
if [ "${code}" -ne 200 ]; then
  if [[ -n "${NC_APP_POD}" ]]; then
    if ! ${KUBECTL} exec -n nextcloud "${NC_APP_POD}" -- php occ user:info "${NEXTCLOUD_ADMIN_USER}" >/tmp/nextcloud-user.txt 2>/dev/null; then
      echo "ERROR: Nextcloud admin login check failed with HTTP ${code} and OCC fallback failed."
      exit 1
    fi
    if ! grep -q -- "- user_id: ${NEXTCLOUD_ADMIN_USER}" /tmp/nextcloud-user.txt; then
      echo "ERROR: Nextcloud admin fallback check did not find expected user id '${NEXTCLOUD_ADMIN_USER}'."
      exit 1
    fi
  else
    echo "ERROR: Nextcloud admin login check failed with HTTP ${code}."
    exit 1
  fi
else
  if ! grep -q "\"id\":\"${NEXTCLOUD_ADMIN_USER}\"" /tmp/nextcloud-user.json; then
    echo "ERROR: Nextcloud admin user response did not match expected id."
    exit 1
  fi
fi

if [[ -n "${NC_APP_POD}" ]]; then
  if ! ${KUBECTL} exec -n nextcloud "${NC_APP_POD}" -- php occ config:system:get overwriteprotocol | grep -qx "https"; then
    echo "ERROR: Nextcloud overwriteprotocol is not configured as https."
    exit 1
  fi

  if ! ${KUBECTL} exec -n nextcloud "${NC_APP_POD}" -- php occ config:system:get memcache.locking | grep -Fxq '\OC\Memcache\Redis'; then
    echo "ERROR: Nextcloud memcache.locking is not configured to Redis."
    exit 1
  fi
fi

dashboard_code=$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 "https://nextcloud.kosmos.local/apps/dashboard/")
if [ "${dashboard_code}" -eq 403 ]; then
  echo "ERROR: Nextcloud route /apps/dashboard/ returned 403 (post-SSO redirect target is broken)."
  exit 1
fi

echo "OK: Nextcloud installed and admin authentication succeeded."
