#!/usr/bin/env bash
set -euo pipefail

source .env

TRAEFIK_IP="127.0.0.2"

declare -A HOST_PATHS
HOST_PATHS["traefik.kosmos.local"]="/api/rawdata"
HOST_PATHS["authentik.kosmos.local"]="/if/user/"
HOST_PATHS["openbao.kosmos.local"]="/v1/sys/health"
HOST_PATHS["minio.kosmos.local"]="/api/v1/login"
HOST_PATHS["minio-api.kosmos.local"]="/minio/health/live"
HOST_PATHS["nextcloud.kosmos.local"]="/status.php"
HOST_PATHS["forgejo.kosmos.local"]="/"
HOST_PATHS["coolify.kosmos.local"]="/api/health"
HOST_PATHS["www.kosmos.local"]="/"
HOST_PATHS["mailpit.kosmos.local"]="/api/v1/info"

for host in "${!HOST_PATHS[@]}"; do
  path="${HOST_PATHS[$host]}"
  url="https://${host}${path}"

  extra_args=()
  if [[ "${host}" = "mailpit.kosmos.local" ]]; then
    if [[ -z "${MAILPIT_UI_USER:-}" || -z "${MAILPIT_UI_PASSWORD:-}" ]]; then
      echo "ERROR: MAILPIT_UI_USER/MAILPIT_UI_PASSWORD required for ${url}"
      exit 1
    fi
    auth_header="$(printf '%s' "${MAILPIT_UI_USER}:${MAILPIT_UI_PASSWORD}" | base64 -w 0)"
    extra_args=(-H "Authorization: Basic ${auth_header}")
  fi

  code="000"
  for i in $(seq 1 30); do
    code="$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" \
      --insecure --location --connect-timeout 5 --max-time 15 \
      --resolve "${host}:443:${TRAEFIK_IP}" --resolve "${host}:80:${TRAEFIK_IP}" \
      "${extra_args[@]}" "${url}" 2>/dev/null || echo "000")"
    if [[ "${code}" -ge 200 && "${code}" -lt 400 ]]; then
      break
    fi
    sleep 2
  done

  if [[ "${code}" -lt 200 || "${code}" -ge 400 ]]; then
    echo "ERROR: ${url} failed with HTTP ${code}"
    exit 1
  fi
  echo "OK: ${url} -> HTTP ${code}"
done
