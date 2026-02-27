#!/usr/bin/env bash
set -euo pipefail

mapfile -t hosts < <(grep -oE 'Host\(`[^`]+`\)' .infra/docker-compose.yml | sed -E 's/Host\(`([^`]+)`\)/\1/' | sort -u)
if [ ${#hosts[@]} -eq 0 ]; then
  echo "ERROR: No exposed Host() rules found in compose labels."
  exit 1
fi

for host in "${hosts[@]}"; do
  url="https://${host}"
  target_url="${url}"
  if [ "${host}" = "minio-api.kosmos.local" ]; then
    target_url="${url}/minio/health/live"
  elif [ "${host}" = "mailpit.kosmos.local" ]; then
    target_url="${url}/api/v1/info"
  elif [ "${host}" = "registry.kosmos.local" ]; then
    target_url="${url}/v2/"
  fi

  code="000"
  for i in $(seq 1 30); do
    if [ "${host}" = "mailpit.kosmos.local" ]; then
      if [ -z "${MAILPIT_UI_USER:-}" ] || [ -z "${MAILPIT_UI_PASSWORD:-}" ]; then
        echo "ERROR: MAILPIT_UI_USER/MAILPIT_UI_PASSWORD are required to test ${url}"
        exit 1
      fi
      auth_header=$(printf '%s' "${MAILPIT_UI_USER}:${MAILPIT_UI_PASSWORD}" | base64 -w 0)
      code=$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 -H "Authorization: Basic ${auth_header}" "${target_url}")
    else
      code=$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 "${target_url}")
    fi

    if [ "${code}" -eq 200 ]; then
      break
    fi
    if [ "${host}" = "mailpit.kosmos.local" ] && [ "${code}" -ge 200 ] && [ "${code}" -lt 500 ]; then
      break
    fi
    sleep 2
  done

  if [ "${host}" = "mailpit.kosmos.local" ]; then
    if [ "${code}" -lt 200 ] || [ "${code}" -ge 500 ]; then
      echo "ERROR: ${target_url} failed with HTTP ${code}"
      exit 1
    fi
  elif [ "${code}" -ne 200 ]; then
    echo "ERROR: ${target_url} failed with HTTP ${code}"
    exit 1
  fi
  echo "OK: ${target_url} -> HTTP ${code}"
done
