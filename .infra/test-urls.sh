#!/usr/bin/env bash
set -euo pipefail

mapfile -t hosts < <(grep -oE 'Host\(`[^`]+`\)' .infra/docker-compose.yml | sed -E 's/Host\(`([^`]+)`\)/\1/' | sort -u)
if [ ${#hosts[@]} -eq 0 ]; then
  echo "ERROR: No exposed Host() rules found in compose labels."
  exit 1
fi

TRAEFIK_APP_IP="$(docker inspect -f '{{ .NetworkSettings.Networks.kosmos_app_net.IPAddress }}' traefik 2>/dev/null || true)"
if [ -z "${TRAEFIK_APP_IP}" ]; then
  echo "ERROR: Could not resolve traefik IP on kosmos_app_net."
  exit 1
fi

for host in "${hosts[@]}"; do
  url="https://${host}"
  target_url="${url}"
  if [ "${host}" = "minio-api.kosmos.local" ]; then
    target_url="${url}/minio/health/live"
  elif [ "${host}" = "mailpit.kosmos.local" ]; then
    target_url="${url}/api/v1/info"
  elif [ "${host}" = "coolify.kosmos.local" ]; then
    target_url="${url}/api/health"
  elif [ "${host}" = "traefik.kosmos.local" ]; then
    target_url="${url}/api/rawdata"
  elif [ "${host}" = "registry.kosmos.local" ]; then
    target_url="${url}/v2/"
  elif [ "${host}" = "authentik.kosmos.local" ]; then
    target_url="${url}/if/user/"
  elif [ "${host}" = "nextcloud.kosmos.local" ]; then
    target_url="${url}/status.php"
  fi

  auth_header=""
  if [ "${host}" = "mailpit.kosmos.local" ]; then
    if [ -z "${MAILPIT_UI_USER:-}" ] || [ -z "${MAILPIT_UI_PASSWORD:-}" ]; then
      echo "ERROR: MAILPIT_UI_USER/MAILPIT_UI_PASSWORD are required to test ${url}"
      exit 1
    fi
    auth_header=$(printf '%s' "${MAILPIT_UI_USER}:${MAILPIT_UI_PASSWORD}" | base64 -w 0)
  fi

  code="000"
  for i in $(seq 1 30); do
    if [ "${host}" = "mailpit.kosmos.local" ]; then
      code=$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 -H "Authorization: Basic ${auth_header}" "${target_url}")
    else
      code=$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 "${target_url}")
    fi

    if [ "${code}" -ge 200 ] && [ "${code}" -lt 400 ]; then
      break
    fi
    sleep 2
  done

  if [ "${code}" -lt 200 ] || [ "${code}" -ge 400 ]; then
    fallback_code="000"
    for j in $(seq 1 30); do
      if [ "${host}" = "mailpit.kosmos.local" ]; then
        fallback_code=$(docker run --rm --network kosmos_app_net curlimages/curl:8.14.1 \
          --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location \
          --connect-timeout 5 --max-time 15 -H "Authorization: Basic ${auth_header}" \
          --resolve "${host}:443:${TRAEFIK_APP_IP}" "${target_url}" || true)
      else
        fallback_code=$(docker run --rm --network kosmos_app_net curlimages/curl:8.14.1 \
          --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location \
          --connect-timeout 5 --max-time 15 --resolve "${host}:443:${TRAEFIK_APP_IP}" "${target_url}" || true)
      fi

      if [ "${fallback_code}" -ge 200 ] && [ "${fallback_code}" -lt 400 ]; then
        break
      fi

      sleep 2
    done

    if [ "${fallback_code}" -lt 200 ] || [ "${fallback_code}" -ge 400 ]; then
      echo "ERROR: ${target_url} failed with HTTP ${code} (fallback HTTP ${fallback_code})"
      exit 1
    fi

    echo "WARN: ${target_url} host probe HTTP ${code}; fallback probe passed with HTTP ${fallback_code}"
    continue
  fi
  echo "OK: ${target_url} -> HTTP ${code}"
done
