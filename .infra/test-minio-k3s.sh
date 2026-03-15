#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source .env

if [[ -z "${STORAGE_PATH:-}" ]]; then
  echo "ERROR: STORAGE_PATH must be set in .env" >&2
  exit 1
fi

docker compose --env-file .env -f .infra/docker-compose.yml up -d traefik k3s minio-sso-launcher >/dev/null

TRAEFIK_APP_IP="$(docker inspect -f '{{ .NetworkSettings.Networks.kosmos_app_net.IPAddress }}' traefik 2>/dev/null || true)"
if [[ -z "${TRAEFIK_APP_IP}" ]]; then
  echo "ERROR: Could not resolve traefik IP on kosmos_app_net." >&2
  exit 1
fi

for ((i=1; i<=60; i++)); do
  minio_login_code="$(docker run --rm --network kosmos_app_net curlimages/curl:8.14.1 \
    --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location \
    --connect-timeout 5 --max-time 15 --resolve "minio.kosmos.local:443:${TRAEFIK_APP_IP}" \
    "https://minio.kosmos.local/api/v1/login" || true)"
  minio_api_code="$(docker run --rm --network kosmos_app_net curlimages/curl:8.14.1 \
    --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location \
    --connect-timeout 5 --max-time 15 --resolve "minio-api.kosmos.local:443:${TRAEFIK_APP_IP}" \
    "https://minio-api.kosmos.local/minio/health/live" || true)"

  if [[ "${minio_login_code}" -eq 200 ]] && [[ "${minio_api_code}" -eq 200 ]]; then
    break
  fi

  if [[ "$i" -eq 60 ]]; then
    echo "ERROR: MinIO endpoints not ready (minio.kosmos.local=${minio_login_code}, minio-api.kosmos.local=${minio_api_code})." >&2
    exit 1
  fi

  sleep 2
done

docker run --rm \
  -v "$(pwd):/repo" \
  -w /repo \
  --env-file .env \
  --env-file "${STORAGE_PATH}/openbao/compose.runtime.env" \
  --network host \
  --add-host kosmos.local:"${TRAEFIK_APP_IP}" \
  --add-host nextcloud.kosmos.local:"${TRAEFIK_APP_IP}" \
  --add-host www.kosmos.local:"${TRAEFIK_APP_IP}" \
  --add-host authentik.kosmos.local:"${TRAEFIK_APP_IP}" \
  --add-host openbao.kosmos.local:"${TRAEFIK_APP_IP}" \
  --add-host forgejo.kosmos.local:"${TRAEFIK_APP_IP}" \
  --add-host minio.kosmos.local:"${TRAEFIK_APP_IP}" \
  --add-host minio-api.kosmos.local:"${TRAEFIK_APP_IP}" \
  -e CI=1 \
  mcr.microsoft.com/playwright:v1.50.1-jammy \
  sh -lc "cd /repo/tests/e2e && npm ci --no-audit --no-fund && npx playwright test --config=playwright.config.js specs/smoke.spec.js specs/sso-login.spec.js -g 'MinIO'"
