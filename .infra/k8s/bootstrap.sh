#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
K3D_CLUSTER_NAME="kosmos-local"
SKOPEO_IMAGE="quay.io/skopeo/stable:v1.16.1"
DEMO_IMAGE_SOURCE="docker://docker.io/library/nginx:1.29.2-alpine"
DEMO_IMAGE_FALLBACK_SOURCE="docker-daemon:fholzer/nginx-brotli:v1.28.0"
DEMO_IMAGE_TARGET="docker://registry:5000/kosmos/demo-nginx:1.29.2-alpine"

# k3s app images — seeded from local Docker daemon to avoid Docker Hub rate-limits
VECTOR_IMAGE_LOCAL="docker-daemon:timberio/vector:0.38.0-alpine"
VECTOR_IMAGE_TARGET="docker://registry:5000/kosmos/vector:0.38.0-alpine"
OPENBAO_IMAGE_LOCAL="docker-daemon:openbao/openbao:2.5.0"
OPENBAO_IMAGE_TARGET="docker://registry:5000/kosmos/openbao:2.5.0"
MINIO_IMAGE_LOCAL="docker-daemon:minio/minio:RELEASE.2025-04-22T22-12-26Z-cpuv1"
MINIO_IMAGE_TARGET="docker://registry:5000/kosmos/minio:RELEASE.2025-04-22T22-12-26Z-cpuv1"
MARIADB_IMAGE_LOCAL="docker-daemon:mariadb:12.2.2"
MARIADB_IMAGE_TARGET="docker://registry:5000/kosmos/mariadb:12.2.2"
WORDPRESS_IMAGE_LOCAL="docker-daemon:wordpress:6.9.1-php8.4-apache"
WORDPRESS_IMAGE_TARGET="docker://registry:5000/kosmos/wordpress:6.9.1-php8.4-apache"
NEXTCLOUD_IMAGE_LOCAL="docker-daemon:nextcloud:32-fpm"
NEXTCLOUD_IMAGE_TARGET="docker://registry:5000/kosmos/nextcloud:32-fpm"
NGINX_BROTLI_IMAGE_LOCAL="docker-daemon:fholzer/nginx-brotli:v1.28.0"
NGINX_BROTLI_IMAGE_TARGET="docker://registry:5000/kosmos/nginx-brotli:v1.28.0"
FORGEJO_IMAGE_LOCAL="docker-daemon:codeberg.org/forgejo/forgejo:14.0.2-rootless"
FORGEJO_IMAGE_TARGET="docker://registry:5000/kosmos/forgejo:14.0.2-rootless"
COOLIFY_IMAGE_LOCAL="docker-daemon:ghcr.io/coollabsio/coolify:4.0.0-beta.463"
COOLIFY_IMAGE_TARGET="docker://registry:5000/kosmos/coolify:4.0.0-beta.463"
COOLIFY_REALTIME_IMAGE_LOCAL="docker-daemon:ghcr.io/coollabsio/coolify-realtime:1.0.10"
COOLIFY_REALTIME_IMAGE_TARGET="docker://registry:5000/kosmos/coolify-realtime:1.0.10"
CROWDSEC_IMAGE_LOCAL="docker-daemon:crowdsecurity/crowdsec:latest"
CROWDSEC_IMAGE_TARGET="docker://registry:5000/kosmos/crowdsec:latest"
PYTHON_IMAGE_LOCAL="docker-daemon:python:3.12-alpine"
PYTHON_IMAGE_TARGET="docker://registry:5000/kosmos/python:3.12-alpine"
AUTHENTIK_IMAGE_LOCAL="docker-daemon:authentik/server:2025.12.3"
AUTHENTIK_IMAGE_TARGET="docker://registry:5000/kosmos/authentik-server:2025.12.3"
TRAEFIK_IMAGE_LOCAL="docker-daemon:traefik:v3.6.7"
TRAEFIK_IMAGE_TARGET="docker://registry:5000/kosmos/traefik:v3.6.7"
POSTGRESQL_IMAGE_LOCAL="docker-daemon:postgres:18-alpine"
POSTGRESQL_IMAGE_TARGET="docker://registry:5000/kosmos/postgresql:18-alpine"
REDIS_IMAGE_LOCAL="docker-daemon:redis:8-alpine"
REDIS_IMAGE_TARGET="docker://registry:5000/kosmos/redis:8-alpine"
ALPINE_IMAGE_LOCAL="docker-daemon:alpine:3.20.3"
ALPINE_IMAGE_TARGET="docker://registry:5000/kosmos/alpine:3.20.3"
REGISTRY_IMAGE_LOCAL="docker-daemon:registry:3.0.0"
REGISTRY_IMAGE_TARGET="docker://registry:5000/kosmos/registry:3.0.0"
MAILPIT_IMAGE_LOCAL="docker-daemon:axllent/mailpit:v1.28.2"
MAILPIT_IMAGE_TARGET="docker://registry:5000/kosmos/mailpit:v1.28.2"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

RUNTIME_ENV_FILE="${STORAGE_PATH}/openbao/compose.runtime.env"
if [[ -f "${RUNTIME_ENV_FILE}" ]]; then
  set -a
  source "${RUNTIME_ENV_FILE}"
  set +a
fi

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

mkdir -p "${STORAGE_PATH}/logs"
mkdir -p "${STORAGE_PATH}/openbao/data"
mkdir -p "${STORAGE_PATH}/minio"
mkdir -p "${STORAGE_PATH}/mariadb"
mkdir -p "${STORAGE_PATH}/wordpress/html"
mkdir -p "${STORAGE_PATH}/nextcloud/html"
mkdir -p "${STORAGE_PATH}/nextcloud/data"
mkdir -p "${STORAGE_PATH}/nextcloud/apps"
mkdir -p "${STORAGE_PATH}/nextcloud/config"
mkdir -p "${STORAGE_PATH}/forgejo/data"
mkdir -p "${STORAGE_PATH}/forgejo/app_ini"
mkdir -p "${STORAGE_PATH}/forgejo/config"
mkdir -p "${STORAGE_PATH}/coolify/ssh"
mkdir -p "${STORAGE_PATH}/coolify/applications"
mkdir -p "${STORAGE_PATH}/coolify/databases"
mkdir -p "${STORAGE_PATH}/coolify/services"
mkdir -p "${STORAGE_PATH}/coolify/backups"
mkdir -p "${STORAGE_PATH}/crowdsec/data"
mkdir -p "${STORAGE_PATH}/crowdsec/config"
mkdir -p "${STORAGE_PATH}/postgres"
mkdir -p "${STORAGE_PATH}/redis"
mkdir -p "${STORAGE_PATH}/registry"
mkdir -p "${STORAGE_PATH}/mailpit"
mkdir -p "${STORAGE_PATH}/k3s/kubeconfig"

docker network create kosmos_app_net 2>/dev/null || true

if ! docker ps -q --filter "name=^registry$" | grep -q .; then
  docker rm -f registry 2>/dev/null || true
  docker run -d --name registry \
    --network kosmos_app_net \
    --restart unless-stopped \
    -e REGISTRY_STORAGE_DELETE_ENABLED=true \
    -v "${STORAGE_PATH}/registry:/var/lib/registry" \
    registry:3.0.0 >/dev/null
fi

for ((i=1; i<=30; i++)); do
  if docker run --rm --network kosmos_app_net curlimages/curl:8.14.1 -fsS http://registry:5000/v2/ >/dev/null 2>&1; then
    break
  fi
  if [[ "$i" -eq 30 ]]; then
    echo "Local registry was not ready after 30 attempts" >&2
    exit 1
  fi
  sleep 2
done

if ! docker run --rm --network kosmos_app_net "${SKOPEO_IMAGE}" inspect --tls-verify=false "${DEMO_IMAGE_TARGET}" >/dev/null 2>&1; then
  if ! docker run --rm --network kosmos_app_net "${SKOPEO_IMAGE}" copy --all --dest-tls-verify=false "${DEMO_IMAGE_SOURCE}" "${DEMO_IMAGE_TARGET}" >/dev/null 2>&1; then
    docker run --rm --network kosmos_app_net -v /var/run/docker.sock:/var/run/docker.sock "${SKOPEO_IMAGE}" \
      copy --all --dest-tls-verify=false "${DEMO_IMAGE_FALLBACK_SOURCE}" "${DEMO_IMAGE_TARGET}" >/dev/null
  fi
fi

seed_image_from_daemon() {
  local src="$1" target="$2"
  if ! docker run --rm --network kosmos_app_net "${SKOPEO_IMAGE}" inspect --tls-verify=false "${target}" >/dev/null 2>&1; then
    docker run --rm --network kosmos_app_net -v /var/run/docker.sock:/var/run/docker.sock "${SKOPEO_IMAGE}" \
      copy --dest-tls-verify=false "${src}" "${target}" >/dev/null
  fi
}

seed_image_from_daemon "${VECTOR_IMAGE_LOCAL}" "${VECTOR_IMAGE_TARGET}"
seed_image_from_daemon "${OPENBAO_IMAGE_LOCAL}" "${OPENBAO_IMAGE_TARGET}"
seed_image_from_daemon "${MINIO_IMAGE_LOCAL}" "${MINIO_IMAGE_TARGET}"
seed_image_from_daemon "${MARIADB_IMAGE_LOCAL}" "${MARIADB_IMAGE_TARGET}"
seed_image_from_daemon "${WORDPRESS_IMAGE_LOCAL}" "${WORDPRESS_IMAGE_TARGET}"
seed_image_from_daemon "${NEXTCLOUD_IMAGE_LOCAL}" "${NEXTCLOUD_IMAGE_TARGET}"
seed_image_from_daemon "${NGINX_BROTLI_IMAGE_LOCAL}" "${NGINX_BROTLI_IMAGE_TARGET}"
seed_image_from_daemon "${FORGEJO_IMAGE_LOCAL}" "${FORGEJO_IMAGE_TARGET}"
seed_image_from_daemon "${COOLIFY_IMAGE_LOCAL}" "${COOLIFY_IMAGE_TARGET}"
seed_image_from_daemon "${COOLIFY_REALTIME_IMAGE_LOCAL}" "${COOLIFY_REALTIME_IMAGE_TARGET}"
seed_image_from_daemon "${CROWDSEC_IMAGE_LOCAL}" "${CROWDSEC_IMAGE_TARGET}"
seed_image_from_daemon "${PYTHON_IMAGE_LOCAL}" "${PYTHON_IMAGE_TARGET}"
seed_image_from_daemon "${AUTHENTIK_IMAGE_LOCAL}" "${AUTHENTIK_IMAGE_TARGET}"
seed_image_from_daemon "${TRAEFIK_IMAGE_LOCAL}" "${TRAEFIK_IMAGE_TARGET}"
seed_image_from_daemon "${POSTGRESQL_IMAGE_LOCAL}" "${POSTGRESQL_IMAGE_TARGET}"
seed_image_from_daemon "${REDIS_IMAGE_LOCAL}" "${REDIS_IMAGE_TARGET}"
seed_image_from_daemon "${ALPINE_IMAGE_LOCAL}" "${ALPINE_IMAGE_TARGET}"
seed_image_from_daemon "${REGISTRY_IMAGE_LOCAL}" "${REGISTRY_IMAGE_TARGET}"
seed_image_from_daemon "${MAILPIT_IMAGE_LOCAL}" "${MAILPIT_IMAGE_TARGET}"

if docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock -v /var/run/docker.sock:/var/run/docker.sock "${K3D_IMAGE}" k3d cluster list | grep -q "${K3D_CLUSTER_NAME}"; then
  docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock \
    -v /var/run/docker.sock:/var/run/docker.sock \
    "${K3D_IMAGE}" \
    k3d cluster delete "${K3D_CLUSTER_NAME}" >/dev/null
fi

docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v "${ROOT_DIR}:${ROOT_DIR}" \
  -v "${STORAGE_PATH}/logs:${STORAGE_PATH}/logs" \
  -v "${STORAGE_PATH}:${STORAGE_PATH}" \
  -v "${ROOT_DIR}/.infra/k8s/registries.yaml:/k3d/registries.yaml:ro" \
  "${K3D_IMAGE}" \
  k3d cluster create "${K3D_CLUSTER_NAME}" \
  --wait \
  --agents 1 \
  --network kosmos_app_net \
  --port "127.0.0.2:80:30080@server:0" \
  --port "127.0.0.2:443:30443@server:0" \
  --volume "/var/run/docker.sock:/var/run/docker.sock@all" \
  --volume "${STORAGE_PATH}/logs:/logs@all" \
  --volume "${STORAGE_PATH}:/storage@all" \
  --volume "${ROOT_DIR}/.infra/traefik/certs:/certs@all" \
  --volume "${ROOT_DIR}/.infra/blocklist:/blocklist@all" \
  --volume "${ROOT_DIR}/.infra/wordpress:/bootstrap-wp@all" \
  --registry-config /k3d/registries.yaml \
  --k3s-arg '--tls-san=localhost2@server:*' \
  --k3s-arg '--tls-san=127.0.0.2@server:*' \
  --k3s-arg '--disable=traefik@server:*' \
  --k3s-arg '--disable=servicelb@server:*' >/dev/null

docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock -v /var/run/docker.sock:/var/run/docker.sock "${K3D_IMAGE}" \
  k3d kubeconfig get "${K3D_CLUSTER_NAME}" > "${KUBECONFIG_PATH}"

for node in k3d-kosmos-local-server-0 k3d-kosmos-local-agent-0; do
  docker network connect kosmos_data_net "${node}" >/dev/null 2>&1 || true
done

sed -i 's#https://0.0.0.0:#https://localhost2:#' "${KUBECONFIG_PATH}"

ATTEMPTS=90
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig get nodes >/dev/null 2>&1; then
    break
  fi
  if [[ "$i" -eq "${ATTEMPTS}" ]]; then
    echo "k3s API was not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
  sleep "${SLEEP_SECONDS}"
done

b64() {
  printf '%s' "$1" | base64 -w 0
}

if [[ -d "${ROOT_DIR}/.k3s/apps/registry/k8s" ]]; then
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/registry/k8s:/registry-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /registry-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/registry/k8s:/registry-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /registry-manifests/deployment.yaml \
      -f /registry-manifests/service.yaml >/dev/null

  for ((i=1; i<=60; i++)); do
    if docker run --rm --network host --add-host localhost2:127.0.0.1 \
      -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
      "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig -n registry \
        rollout status deployment/registry --timeout=5s >/dev/null 2>&1; then
      break
    fi
    if [[ "$i" -eq 60 ]]; then
      echo "ERROR: Registry Deployment not ready after 60 attempts" >&2
      exit 1
    fi
    sleep 5
  done

  docker stop registry 2>/dev/null || true
  docker rm registry 2>/dev/null || true
fi

docker run --rm --network host --add-host localhost2:127.0.0.1 \
  -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
  -v "${ROOT_DIR}/.infra/k8s:/manifests:ro" \
  "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /manifests/apps/demo/namespace.yaml >/dev/null

docker run --rm --network host --add-host localhost2:127.0.0.1 \
  -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
  -v "${ROOT_DIR}/.infra/k8s:/manifests:ro" \
  "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /manifests/apps/demo/deployment.yaml -f /manifests/apps/demo/service.yaml >/dev/null

if [[ -d "${ROOT_DIR}/.k3s/apps/mailpit/k8s" ]]; then
  mailpit_ui_password="${KOSMOS_SECRET_MAILPIT_UI_PASSWORD:-${MAILPIT_UI_PASSWORD:-}}"
  mailpit_smtp_password="${KOSMOS_SECRET_MAILPIT_SMTP_PASSWORD:-${MAILPIT_SMTP_PASSWORD:-}}"
  if [[ -z "${MAILPIT_UI_USER:-}" || -z "${mailpit_ui_password}" || -z "${MAILPIT_SMTP_USER:-}" || -z "${mailpit_smtp_password}" ]]; then
    echo "MAILPIT_UI_USER, MAILPIT_UI_PASSWORD, MAILPIT_SMTP_USER, MAILPIT_SMTP_PASSWORD must be set in .env/runtime env" >&2
    exit 1
  fi

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/mailpit/k8s:/mailpit-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /mailpit-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: mailpit-env
  namespace: mailpit
type: Opaque
data:
  MP_UI_AUTH: $(b64 "${MAILPIT_UI_USER}:${mailpit_ui_password}")
  MP_SMTP_AUTH: $(b64 "${MAILPIT_SMTP_USER}:${mailpit_smtp_password}")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/mailpit/k8s:/mailpit-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /mailpit-manifests/deployment.yaml \
      -f /mailpit-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/postgresql/k8s" ]]; then
  postgres_password="${KOSMOS_SECRET_POSTGRES_PASSWORD:-${POSTGRES_PASSWORD:-}}"
  if [[ -z "${POSTGRES_DB:-}" || -z "${POSTGRES_USER:-}" || -z "${postgres_password}" ]]; then
    echo "POSTGRES_DB, POSTGRES_USER, and POSTGRES_PASSWORD must be set in .env/runtime env" >&2
    exit 1
  fi

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/postgresql/k8s:/postgresql-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /postgresql-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: postgresql-env
  namespace: postgresql
type: Opaque
data:
  POSTGRES_DB: $(b64 "${POSTGRES_DB}")
  POSTGRES_USER: $(b64 "${POSTGRES_USER}")
  POSTGRES_PASSWORD: $(b64 "${postgres_password}")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/postgresql/k8s:/postgresql-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /postgresql-manifests/statefulset.yaml \
      -f /postgresql-manifests/service.yaml >/dev/null

  # Wait for PostgreSQL to be ready before dependent services start
  for ((i=1; i<=60; i++)); do
    if docker run --rm --network host --add-host localhost2:127.0.0.1 \
      -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
      "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig -n postgresql \
        rollout status statefulset/postgresql --timeout=5s >/dev/null 2>&1; then
      break
    fi
    if [[ "$i" -eq 60 ]]; then
      echo "ERROR: PostgreSQL StatefulSet not ready after 60 attempts" >&2
      exit 1
    fi
    sleep 5
  done
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/cache/k8s" ]]; then
  redis_password="${KOSMOS_SECRET_REDIS_PASSWORD:-${REDIS_PASSWORD:-}}"
  if [[ -z "${redis_password}" ]]; then
    echo "REDIS_PASSWORD must be set in .env/runtime env" >&2
    exit 1
  fi

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/cache/k8s:/cache-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /cache-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: cache-env
  namespace: cache
type: Opaque
data:
  REDIS_PASSWORD: $(b64 "${redis_password}")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/cache/k8s:/cache-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /cache-manifests/statefulset.yaml \
      -f /cache-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/openbao-sso-launcher/k8s" ]]; then
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/openbao-sso-launcher/k8s:/openbao-sso-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /openbao-sso-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/openbao-sso-launcher/k8s:/openbao-sso-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /openbao-sso-manifests/configmap.yaml \
      -f /openbao-sso-manifests/deployment.yaml \
      -f /openbao-sso-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/minio-sso-launcher/k8s" ]]; then
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/minio-sso-launcher/k8s:/minio-sso-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /minio-sso-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/minio-sso-launcher/k8s:/minio-sso-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /minio-sso-manifests/configmap.yaml \
      -f /minio-sso-manifests/deployment.yaml \
      -f /minio-sso-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/vector/k8s" ]]; then
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/vector/k8s:/vector-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /vector-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/vector/k8s:/vector-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /vector-manifests/rbac.yaml -f /vector-manifests/configmap.yaml -f /vector-manifests/deployment.yaml -f /vector-manifests/cronjob-log-prune.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/openbao/k8s" ]]; then
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/openbao/k8s:/openbao-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /openbao-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/openbao/k8s:/openbao-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /openbao-manifests/configmap.yaml -f /openbao-manifests/deployment.yaml -f /openbao-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/minio/k8s" ]]; then
  if [[ -z "${MINIO_ROOT_USER:-}" ]]; then
    echo "MINIO_ROOT_USER must be set in .env" >&2
    exit 1
  fi
  if [[ -z "${KOSMOS_SECRET_MINIO_ROOT_PASSWORD:-${MINIO_ROOT_PASSWORD:-}}" ]]; then
    echo "KOSMOS_SECRET_MINIO_ROOT_PASSWORD or MINIO_ROOT_PASSWORD must be set in .env/runtime env" >&2
    exit 1
  fi
  if [[ -z "${AUTHENTIK_MINIO_CLIENT_ID:-}" ]]; then
    echo "AUTHENTIK_MINIO_CLIENT_ID must be set in .env" >&2
    exit 1
  fi
  if [[ -z "${KOSMOS_SECRET_AUTHENTIK_MINIO_CLIENT_SECRET:-${AUTHENTIK_MINIO_CLIENT_SECRET:-}}" ]]; then
    echo "KOSMOS_SECRET_AUTHENTIK_MINIO_CLIENT_SECRET or AUTHENTIK_MINIO_CLIENT_SECRET must be set in .env/runtime env" >&2
    exit 1
  fi

  minio_root_password="${KOSMOS_SECRET_MINIO_ROOT_PASSWORD:-${MINIO_ROOT_PASSWORD}}"
  minio_oidc_client_secret="${KOSMOS_SECRET_AUTHENTIK_MINIO_CLIENT_SECRET:-${AUTHENTIK_MINIO_CLIENT_SECRET}}"
  minio_root_user_b64="$(printf '%s' "${MINIO_ROOT_USER}" | base64 -w 0)"
  minio_root_password_b64="$(printf '%s' "${minio_root_password}" | base64 -w 0)"
  minio_client_id_b64="$(printf '%s' "${AUTHENTIK_MINIO_CLIENT_ID}" | base64 -w 0)"
  minio_client_secret_b64="$(printf '%s' "${minio_oidc_client_secret}" | base64 -w 0)"

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/minio/k8s:/minio-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /minio-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: minio-env
  namespace: minio
type: Opaque
data:
  MINIO_ROOT_USER: ${minio_root_user_b64}
  MINIO_ROOT_PASSWORD: ${minio_root_password_b64}
  MINIO_IDENTITY_OPENID_CLIENT_ID_PRIMARY: ${minio_client_id_b64}
  MINIO_IDENTITY_OPENID_CLIENT_SECRET_PRIMARY: ${minio_client_secret_b64}
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/minio/k8s:/minio-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /minio-manifests/deployment.yaml -f /minio-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/authentik/k8s" ]]; then
  required_authentik_vars=(
    AUTHENTIK_DB
    AUTHENTIK_DB_USER
    AUTHENTIK_FORGEJO_CLIENT_ID
    AUTHENTIK_NEXTCLOUD_CLIENT_ID
    AUTHENTIK_MINIO_CLIENT_ID
    AUTHENTIK_WORDPRESS_CLIENT_ID
    KOSMOS_SSO_USER
    KOSMOS_SSO_EMAIL
  )

  for var_name in "${required_authentik_vars[@]}"; do
    if [[ -z "${!var_name:-}" ]]; then
      echo "${var_name} must be set in .env" >&2
      exit 1
    fi
  done

  authentik_db_password="${KOSMOS_SECRET_AUTHENTIK_DB_PASSWORD:-${AUTHENTIK_DB_PASSWORD:-}}"
  authentik_secret_key="${KOSMOS_SECRET_AUTHENTIK_SECRET_KEY:-${AUTHENTIK_SECRET_KEY:-}}"
  kosmos_sso_password="${KOSMOS_SECRET_KOSMOS_SSO_PASSWORD:-${KOSMOS_SSO_PASSWORD:-}}"
  authentik_forgejo_client_secret="${KOSMOS_SECRET_AUTHENTIK_FORGEJO_CLIENT_SECRET:-${AUTHENTIK_FORGEJO_CLIENT_SECRET:-}}"
  authentik_nextcloud_client_secret="${KOSMOS_SECRET_AUTHENTIK_NEXTCLOUD_CLIENT_SECRET:-${AUTHENTIK_NEXTCLOUD_CLIENT_SECRET:-}}"
  authentik_minio_client_secret="${KOSMOS_SECRET_AUTHENTIK_MINIO_CLIENT_SECRET:-${AUTHENTIK_MINIO_CLIENT_SECRET:-}}"
  authentik_openbao_client_id="${AUTHENTIK_OPENBAO_CLIENT_ID:-kosmos-openbao-client}"
  authentik_openbao_client_secret="${KOSMOS_SECRET_AUTHENTIK_OPENBAO_CLIENT_SECRET:-${AUTHENTIK_OPENBAO_CLIENT_SECRET:-}}"
  authentik_wordpress_client_secret="${KOSMOS_SECRET_AUTHENTIK_WORDPRESS_CLIENT_SECRET:-${AUTHENTIK_WORDPRESS_CLIENT_SECRET:-}}"

  if [[ -z "${authentik_db_password}" || -z "${authentik_secret_key}" || -z "${kosmos_sso_password}" || -z "${authentik_forgejo_client_secret}" || -z "${authentik_nextcloud_client_secret}" || -z "${authentik_minio_client_secret}" || -z "${authentik_openbao_client_secret}" || -z "${authentik_wordpress_client_secret}" ]]; then
    echo "Authentik secret variables must be set in .env/runtime env." >&2
    exit 1
  fi

  authentik_postgres_host="postgresql.postgresql.svc.cluster.local"
  authentik_redis_host="cache.cache.svc.cluster.local"

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/authentik/k8s:/authentik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /authentik-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: authentik-env
  namespace: authentik
type: Opaque
data:
  AUTHENTIK_POSTGRESQL__HOST: $(b64 "${authentik_postgres_host}")
  AUTHENTIK_REDIS__HOST: $(b64 "${authentik_redis_host}")
  AUTHENTIK_POSTGRESQL__NAME: $(b64 "${AUTHENTIK_DB}")
  AUTHENTIK_POSTGRESQL__USER: $(b64 "${AUTHENTIK_DB_USER}")
  AUTHENTIK_POSTGRESQL__PASSWORD: $(b64 "${authentik_db_password}")
  AUTHENTIK_SECRET_KEY: $(b64 "${authentik_secret_key}")
  KOSMOS_SSO_USER: $(b64 "${KOSMOS_SSO_USER}")
  KOSMOS_SSO_EMAIL: $(b64 "${KOSMOS_SSO_EMAIL}")
  KOSMOS_SSO_PASSWORD: $(b64 "${kosmos_sso_password}")
  AUTHENTIK_FORGEJO_CLIENT_ID: $(b64 "${AUTHENTIK_FORGEJO_CLIENT_ID}")
  AUTHENTIK_FORGEJO_CLIENT_SECRET: $(b64 "${authentik_forgejo_client_secret}")
  AUTHENTIK_NEXTCLOUD_CLIENT_ID: $(b64 "${AUTHENTIK_NEXTCLOUD_CLIENT_ID}")
  AUTHENTIK_NEXTCLOUD_CLIENT_SECRET: $(b64 "${authentik_nextcloud_client_secret}")
  AUTHENTIK_MINIO_CLIENT_ID: $(b64 "${AUTHENTIK_MINIO_CLIENT_ID}")
  AUTHENTIK_MINIO_CLIENT_SECRET: $(b64 "${authentik_minio_client_secret}")
  AUTHENTIK_OPENBAO_CLIENT_ID: $(b64 "${authentik_openbao_client_id}")
  AUTHENTIK_OPENBAO_CLIENT_SECRET: $(b64 "${authentik_openbao_client_secret}")
  AUTHENTIK_WORDPRESS_CLIENT_ID: $(b64 "${AUTHENTIK_WORDPRESS_CLIENT_ID}")
  AUTHENTIK_WORDPRESS_CLIENT_SECRET: $(b64 "${authentik_wordpress_client_secret}")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.infra/authentik/kosmos-sso-blueprint.yaml:/tmp/kosmos-sso-blueprint.yaml:ro" \
    "${K3D_IMAGE}" sh -lc "kubectl --kubeconfig /kubeconfig -n authentik create configmap authentik-blueprints --from-file=kosmos-sso-blueprint.yaml=/tmp/kosmos-sso-blueprint.yaml --dry-run=client -o yaml | kubectl --kubeconfig /kubeconfig apply -f -" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/authentik/k8s:/authentik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /authentik-manifests/deployment-server.yaml -f /authentik-manifests/deployment-worker.yaml -f /authentik-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/wordpress/k8s" ]]; then
  wordpress_db_password="${KOSMOS_SECRET_WORDPRESS_DB_PASSWORD:-${WORDPRESS_DB_PASSWORD:-${KOSMOS_SECRET_POSTGRES_PASSWORD:-${POSTGRES_PASSWORD:-}}}}"
  wordpress_db_root_password="${KOSMOS_SECRET_WORDPRESS_DB_ROOT_PASSWORD:-${WORDPRESS_DB_ROOT_PASSWORD:-${KOSMOS_SECRET_POSTGRES_PASSWORD:-${POSTGRES_PASSWORD:-}}}}"
  if [[ -z "${wordpress_db_password}" ]]; then
    echo "WORDPRESS_DB_PASSWORD must be set in .env/runtime env" >&2
    exit 1
  fi

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/wordpress/k8s:/wordpress-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /wordpress-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: wordpress-env
  namespace: wordpress
type: Opaque
data:
  WORDPRESS_DB_NAME: $(b64 "${WORDPRESS_DB_NAME:-wordpress}")
  WORDPRESS_DB_USER: $(b64 "${WORDPRESS_DB_USER:-wordpress}")
  WORDPRESS_DB_PASSWORD: $(b64 "${wordpress_db_password}")
  WORDPRESS_DB_ROOT_PASSWORD: $(b64 "${wordpress_db_root_password}")
  KOSMOS_SSO_USER: $(b64 "${KOSMOS_SSO_USER}")
  KOSMOS_SSO_EMAIL: $(b64 "${KOSMOS_SSO_EMAIL}")
  AUTHENTIK_REGISTRATION_API_TOKEN: $(b64 "${KOSMOS_SECRET_AUTHENTIK_REGISTRATION_API_TOKEN:-${AUTHENTIK_REGISTRATION_API_TOKEN:-}}")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/wordpress/k8s:/wordpress-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /wordpress-manifests/configmap-php-ini.yaml \
      -f /wordpress-manifests/deployment-mariadb.yaml \
      -f /wordpress-manifests/service-mariadb.yaml \
      -f /wordpress-manifests/deployment-wordpress.yaml \
      -f /wordpress-manifests/service-wordpress.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/nextcloud/k8s" ]]; then
  nextcloud_db_password="${KOSMOS_SECRET_NEXTCLOUD_DB_PASSWORD:-${NEXTCLOUD_DB_PASSWORD:-}}"
  nextcloud_admin_password="${KOSMOS_SECRET_NEXTCLOUD_ADMIN_PASSWORD:-${NEXTCLOUD_ADMIN_PASSWORD:-}}"
  redis_password="${KOSMOS_SECRET_REDIS_PASSWORD:-${REDIS_PASSWORD:-}}"
  minio_root_password="${KOSMOS_SECRET_MINIO_ROOT_PASSWORD:-${MINIO_ROOT_PASSWORD:-}}"
  mailpit_smtp_password="${KOSMOS_SECRET_MAILPIT_SMTP_PASSWORD:-${MAILPIT_SMTP_PASSWORD:-}}"
  if [[ -z "${nextcloud_db_password}" || -z "${nextcloud_admin_password}" ]]; then
    echo "NEXTCLOUD_DB_PASSWORD and NEXTCLOUD_ADMIN_PASSWORD must be set in .env/runtime env" >&2
    exit 1
  fi

  nextcloud_postgres_host="postgresql.postgresql.svc.cluster.local"
  nextcloud_redis_host="cache.cache.svc.cluster.local"

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/nextcloud/k8s:/nextcloud-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /nextcloud-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: nextcloud-env
  namespace: nextcloud
type: Opaque
data:
  POSTGRES_HOST: $(b64 "${nextcloud_postgres_host}")
  POSTGRES_DB: $(b64 "${NEXTCLOUD_DB}")
  POSTGRES_USER: $(b64 "${NEXTCLOUD_DB_USER}")
  POSTGRES_PASSWORD: $(b64 "${nextcloud_db_password}")
  REDIS_HOST: $(b64 "${nextcloud_redis_host}")
  REDIS_HOST_PASSWORD: $(b64 "${redis_password}")
  NEXTCLOUD_ADMIN_USER: $(b64 "${NEXTCLOUD_ADMIN_USER}")
  NEXTCLOUD_ADMIN_PASSWORD: $(b64 "${nextcloud_admin_password}")
  NEXTCLOUD_TRUSTED_DOMAINS: $(b64 "${NEXTCLOUD_TRUSTED_DOMAINS:-nextcloud.kosmos.local}")
  NEXTCLOUD_OVERWRITE_CLI_URL: $(b64 "${NEXTCLOUD_OVERWRITE_CLI_URL:-https://nextcloud.kosmos.local}")
  NEXTCLOUD_TRUSTED_PROXIES: $(b64 "traefik")
  NEXTCLOUD_MAIL_FROM_ADDRESS: $(b64 "${NEXTCLOUD_MAIL_FROM_ADDRESS:-nextcloud}")
  NEXTCLOUD_MAIL_DOMAIN: $(b64 "${NEXTCLOUD_MAIL_DOMAIN:-kosmos.local}")
  NEXTCLOUD_MAIL_SMTP_HOST: $(b64 "mailpit.mailpit.svc.cluster.local")
  NEXTCLOUD_MAIL_SMTP_PORT: $(b64 "1025")
  MAILPIT_SMTP_USER: $(b64 "${MAILPIT_SMTP_USER}")
  MAILPIT_SMTP_PASSWORD: $(b64 "${mailpit_smtp_password}")
  PHP_MEMORY_LIMIT: $(b64 "1024M")
  PHP_UPLOAD_LIMIT: $(b64 "10G")
  OBJECTSTORE_S3_BUCKET: $(b64 "nextcloud")
  OBJECTSTORE_S3_HOST: $(b64 "k3d-kosmos-local-server-0")
  OBJECTSTORE_S3_PORT: $(b64 "31400")
  OBJECTSTORE_S3_KEY: $(b64 "${MINIO_ROOT_USER}")
  OBJECTSTORE_S3_SECRET: $(b64 "${minio_root_password}")
  OBJECTSTORE_S3_REGION: $(b64 "us-east-1")
  OBJECTSTORE_S3_USEPATH_STYLE: $(b64 "true")
  OBJECTSTORE_S3_SSL: $(b64 "false")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/nextcloud/k8s:/nextcloud-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /nextcloud-manifests/configmap-php-fpm.yaml \
      -f /nextcloud-manifests/configmap-nginx.yaml \
      -f /nextcloud-manifests/deployment-app.yaml \
      -f /nextcloud-manifests/deployment-web.yaml \
      -f /nextcloud-manifests/deployment-scheduler.yaml \
      -f /nextcloud-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/forgejo/k8s" ]]; then
  forgejo_db_password="${KOSMOS_SECRET_FORGEJO_DB_PASSWORD:-${FORGEJO_DB_PASSWORD:-}}"
  forgejo_secret_key="${KOSMOS_SECRET_FORGEJO_SECRET_KEY:-${FORGEJO_SECRET_KEY:-}}"
  mailpit_smtp_password="${KOSMOS_SECRET_MAILPIT_SMTP_PASSWORD:-${MAILPIT_SMTP_PASSWORD:-}}"
  if [[ -z "${forgejo_db_password}" || -z "${forgejo_secret_key}" ]]; then
    echo "FORGEJO_DB_PASSWORD and FORGEJO_SECRET_KEY must be set in .env/runtime env" >&2
    exit 1
  fi

  forgejo_postgres_host="postgresql.postgresql.svc.cluster.local"
  mailpit_host="mailpit.mailpit.svc.cluster.local"

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/forgejo/k8s:/forgejo-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /forgejo-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: forgejo-env
  namespace: forgejo
type: Opaque
data:
  FORGEJO__database__DB_TYPE: $(b64 "postgres")
  FORGEJO__database__HOST: $(b64 "${forgejo_postgres_host}:5432")
  FORGEJO__database__NAME: $(b64 "${FORGEJO_DB}")
  FORGEJO__database__USER: $(b64 "${FORGEJO_DB_USER}")
  FORGEJO__database__PASSWD: $(b64 "${forgejo_db_password}")
  FORGEJO__server__DOMAIN: $(b64 "${FORGEJO_DOMAIN}")
  FORGEJO__server__ROOT_URL: $(b64 "${FORGEJO_ROOT_URL}")
  FORGEJO__server__PROTOCOL: $(b64 "http")
  FORGEJO__server__HTTP_PORT: $(b64 "3000")
  FORGEJO__server__LANDING_PAGE: $(b64 "login")
  FORGEJO__server__DISABLE_SSH: $(b64 "true")
  FORGEJO__service__ENABLE_NOTIFY_MAIL: $(b64 "true")
  FORGEJO__service__REQUIRE_SIGNIN_VIEW: $(b64 "true")
  FORGEJO__service__DISABLE_LOCAL_LOGIN: $(b64 "true")
  FORGEJO__service__REQUIRE_EXTERNAL_REGISTRATION_PASSWORD: $(b64 "false")
  FORGEJO__oauth2_client__ENABLE_AUTO_REGISTRATION: $(b64 "true")
  FORGEJO__oauth2_client__REGISTER_EMAIL_CONFIRM: $(b64 "false")
  FORGEJO__mailer__ENABLED: $(b64 "true")
  FORGEJO__mailer__FROM: $(b64 "${FORGEJO_MAILER_FROM}")
  FORGEJO__mailer__PROTOCOL: $(b64 "smtp")
  FORGEJO__mailer__SMTP_ADDR: $(b64 "${mailpit_host:-mailpit}")
  FORGEJO__mailer__SMTP_PORT: $(b64 "1025")
  FORGEJO__mailer__USER: $(b64 "${MAILPIT_SMTP_USER}")
  FORGEJO__mailer__PASSWD: $(b64 "${mailpit_smtp_password}")
  FORGEJO__security__SECRET_KEY: $(b64 "${forgejo_secret_key}")
  FORGEJO__security__INSTALL_LOCK: $(b64 "true")
  USER_UID: $(b64 "1000")
  USER_GID: $(b64 "1000")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/forgejo/k8s:/forgejo-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /forgejo-manifests/deployment.yaml \
      -f /forgejo-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/coolify/k8s" ]]; then
  coolify_app_key="${KOSMOS_SECRET_COOLIFY_APP_KEY:-${COOLIFY_APP_KEY:-${KOSMOS_SECRET_AUTHENTIK_SECRET_KEY:-${AUTHENTIK_SECRET_KEY:-}}}}"
  coolify_db_password="${KOSMOS_SECRET_COOLIFY_DB_PASSWORD:-${COOLIFY_DB_PASSWORD:-${POSTGRES_PASSWORD:-}}}"
  coolify_pusher_key="${KOSMOS_SECRET_COOLIFY_PUSHER_APP_KEY:-${COOLIFY_PUSHER_APP_KEY:-coolify-key}}"
  coolify_pusher_secret="${KOSMOS_SECRET_COOLIFY_PUSHER_APP_SECRET:-${COOLIFY_PUSHER_APP_SECRET:-coolify-secret}}"
  redis_password="${KOSMOS_SECRET_REDIS_PASSWORD:-${REDIS_PASSWORD:-}}"
  coolify_root_password="${KOSMOS_SECRET_COOLIFY_ROOT_USER_PASSWORD:-${COOLIFY_ROOT_USER_PASSWORD:-}}"

  coolify_postgres_host="postgresql.postgresql.svc.cluster.local"
  coolify_redis_host="cache.cache.svc.cluster.local"

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/coolify/k8s:/coolify-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /coolify-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: coolify-env
  namespace: coolify
type: Opaque
data:
  APP_ID: $(b64 "${COOLIFY_APP_ID:-coolify}")
  APP_NAME: $(b64 "Coolify")
  APP_KEY: $(b64 "${coolify_app_key}")
  APP_ENV: $(b64 "production")
  DB_HOST: $(b64 "${coolify_postgres_host}")
  DB_PORT: $(b64 "5432")
  DB_DATABASE: $(b64 "${COOLIFY_DB:-coolify}")
  DB_USERNAME: $(b64 "${COOLIFY_DB_USER:-coolify}")
  DB_PASSWORD: $(b64 "${coolify_db_password}")
  REDIS_HOST: $(b64 "${coolify_redis_host}")
  REDIS_PORT: $(b64 "6379")
  REDIS_PASSWORD: $(b64 "${redis_password}")
  PUSHER_APP_ID: $(b64 "${COOLIFY_PUSHER_APP_ID:-coolify}")
  PUSHER_APP_KEY: $(b64 "${coolify_pusher_key}")
  PUSHER_APP_SECRET: $(b64 "${coolify_pusher_secret}")
  SOKETI_DEBUG: $(b64 "false")
  SOKETI_DEFAULT_APP_ID: $(b64 "${COOLIFY_PUSHER_APP_ID:-coolify}")
  SOKETI_DEFAULT_APP_KEY: $(b64 "${coolify_pusher_key}")
  SOKETI_DEFAULT_APP_SECRET: $(b64 "${coolify_pusher_secret}")
  TRUSTED_HEADER_AUTH_ENABLED: $(b64 "${COOLIFY_TRUSTED_HEADER_AUTH_ENABLED:-false}")
  ROOT_USERNAME: $(b64 "${COOLIFY_ROOT_USERNAME:-}")
  ROOT_USER_EMAIL: $(b64 "${COOLIFY_ROOT_USER_EMAIL:-}")
  ROOT_USER_PASSWORD: $(b64 "${coolify_root_password}")
EOF" >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/coolify/k8s:/coolify-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /coolify-manifests/deployment-realtime.yaml \
      -f /coolify-manifests/deployment-coolify.yaml \
      -f /coolify-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/crowdsec/k8s" ]]; then
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/crowdsec/k8s:/crowdsec-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /crowdsec-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/crowdsec/k8s:/crowdsec-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /crowdsec-manifests/configmap.yaml \
      -f /crowdsec-manifests/deployment.yaml \
      -f /crowdsec-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/blocklist/k8s" ]]; then
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/blocklist/k8s:/blocklist-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /blocklist-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/blocklist/k8s:/blocklist-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /blocklist-manifests/deployment.yaml \
      -f /blocklist-manifests/service.yaml >/dev/null
fi

if [[ -d "${ROOT_DIR}/.k3s/apps/traefik/k8s" ]]; then
  if [[ -z "${CROWDSEC_BOUNCER_API_KEY:-}" ]]; then
    echo "CROWDSEC_BOUNCER_API_KEY must be set in .env" >&2
    exit 1
  fi

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/traefik/k8s:/traefik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /traefik-manifests/namespace.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/traefik/k8s:/traefik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /traefik-manifests/crds.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/traefik/k8s:/traefik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f /traefik-manifests/rbac.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/traefik/k8s:/traefik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /traefik-manifests/configmap-static.yaml \
      -f /traefik-manifests/configmap-dynamic.yaml >/dev/null

  CROWDSEC_KEY_B64="$(printf '%s' "${CROWDSEC_BOUNCER_API_KEY}" | base64 -w 0)"
  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    "${K3D_IMAGE}" sh -lc "cat <<'EOF' | kubectl --kubeconfig /kubeconfig apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: traefik-crowdsec
  namespace: traefik
type: Opaque
data:
  CROWDSEC_BOUNCER_API_KEY: ${CROWDSEC_KEY_B64}
EOF" >/dev/null

  middlewares_content="$(sed "s|CROWDSEC_BOUNCER_API_KEY_PLACEHOLDER|${CROWDSEC_BOUNCER_API_KEY}|g" "${ROOT_DIR}/.k3s/apps/traefik/k8s/middlewares.yaml")"
  echo "${middlewares_content}" | docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -i "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply -f - >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/traefik/k8s:/traefik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /traefik-manifests/deployment.yaml \
      -f /traefik-manifests/service.yaml >/dev/null

  docker run --rm --network host --add-host localhost2:127.0.0.1 \
    -v "${KUBECONFIG_PATH}:/kubeconfig:ro" \
    -v "${ROOT_DIR}/.k3s/apps/traefik/k8s:/traefik-manifests:ro" \
    "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig apply \
      -f /traefik-manifests/traefik-services.yaml \
      -f /traefik-manifests/ingressroutes.yaml >/dev/null
fi

echo "k3d bootstrap complete."
