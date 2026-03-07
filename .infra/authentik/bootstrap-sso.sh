#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"
BLUEPRINT_PATH="/blueprints/custom/kosmos-sso-blueprint.yaml"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

AUTHENTIK_OPENBAO_CLIENT_ID="${AUTHENTIK_OPENBAO_CLIENT_ID:-kosmos-openbao-client}"
AUTHENTIK_OPENBAO_CLIENT_SECRET="${AUTHENTIK_OPENBAO_CLIENT_SECRET:-change-me-authentik-openbao-client-secret}"

required_vars=(
  KOSMOS_SSO_USER
  KOSMOS_SSO_EMAIL
  KOSMOS_SSO_PASSWORD
  AUTHENTIK_FORGEJO_CLIENT_ID
  AUTHENTIK_FORGEJO_CLIENT_SECRET
  AUTHENTIK_NEXTCLOUD_CLIENT_ID
  AUTHENTIK_NEXTCLOUD_CLIENT_SECRET
  AUTHENTIK_MINIO_CLIENT_ID
  AUTHENTIK_MINIO_CLIENT_SECRET
  AUTHENTIK_OPENBAO_CLIENT_ID
  AUTHENTIK_OPENBAO_CLIENT_SECRET
  AUTHENTIK_WORDPRESS_CLIENT_ID
  AUTHENTIK_WORDPRESS_CLIENT_SECRET
)

for var_name in "${required_vars[@]}"; do
  if [[ -z "${!var_name:-}" ]]; then
    echo "${var_name} must be set in .env" >&2
    exit 1
  fi
done

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d authentik >/dev/null

ATTEMPTS=60
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T authentik \
      python -c 'import urllib.request; urllib.request.urlopen("http://127.0.0.1:9000/")' >/dev/null 2>&1; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "Authentik not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

for ((i=1; i<=ATTEMPTS; i++)); do
  set +e
  apply_output="$(
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T authentik \
      ak apply_blueprint "${BLUEPRINT_PATH}" 2>&1
  )"
  apply_status=$?
  set -e

  if [[ ${apply_status} -eq 0 ]]; then
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T authentik \
      ak shell -c "from authentik.core.models import User; u=User.objects.get(username='${KOSMOS_SSO_USER}'); u.set_password('${KOSMOS_SSO_PASSWORD}'); u.is_active=True; u.save(update_fields=['password','is_active'])" >/dev/null
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T authentik \
      ak shell -c "from authentik.outposts.models import Outpost; from authentik.providers.proxy.models import ProxyProvider; o=Outpost.objects.get(name='authentik Embedded Outpost'); cfg=o._config or {}; cfg['authentik_host']='https://authentik.kosmos.local'; cfg['authentik_host_browser']='https://authentik.kosmos.local'; o._config=cfg; o.save(update_fields=['_config']); o.providers.add(*ProxyProvider.objects.filter(name__in=['kosmos-coolify-proxy-provider','kosmos-wordpress-admin-proxy-provider']))" >/dev/null
    echo "Authentik SSO blueprint applied."
    exit 0
  fi

  if echo "${apply_output}" | grep -qiE "Blueprint invalid|Entry invalid|authorization_flow.*null"; then
    sleep "${SLEEP_SECONDS}"
    continue
  fi

  echo "${apply_output}" >&2
  exit 1
done

echo "Failed to apply Authentik SSO blueprint after ${ATTEMPTS} attempts." >&2
exit 1
