#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source .env

if [[ -z "${STORAGE_PATH:-}" ]]; then
  echo "ERROR: STORAGE_PATH must be set in .env" >&2
  exit 1
fi

docker compose --env-file .env -f .infra/docker-compose.yml up -d traefik k3s openbao-sso-launcher >/dev/null

TRAEFIK_APP_IP="$(docker inspect -f '{{ .NetworkSettings.Networks.kosmos_app_net.IPAddress }}' traefik 2>/dev/null || true)"
if [[ -z "${TRAEFIK_APP_IP}" ]]; then
  echo "ERROR: Could not resolve traefik IP on kosmos_app_net." >&2
  exit 1
fi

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
  -e CI=1 \
  mcr.microsoft.com/playwright:v1.50.1-jammy \
  sh -lc "cd /repo/tests/e2e && npm ci --no-audit --no-fund && npx playwright test --config=playwright.config.js specs/openbao-sso.spec.js specs/openbao-secrets.spec.js"
