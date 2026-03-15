#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
FORGEJO_CONFIG="/var/lib/gitea/custom/conf/app.ini"
AUTH_SOURCE_NAME="authentik"
DISCOVERY_URL="https://authentik.kosmos.local/application/o/kosmos-forgejo/.well-known/openid-configuration"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

set -a
source "${ENV_FILE}"
set +a

if [[ -z "${AUTHENTIK_FORGEJO_CLIENT_ID:-}" || -z "${AUTHENTIK_FORGEJO_CLIENT_SECRET:-}" ]]; then
  echo "AUTHENTIK_FORGEJO_CLIENT_ID/AUTHENTIK_FORGEJO_CLIENT_SECRET must be set in .env" >&2
  exit 1
fi

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

k3s_kubectl() {
  docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig "$@"
}

if ! k3s_kubectl -n forgejo get deployment forgejo >/dev/null 2>&1; then
  echo "Forgejo k3s deployment is missing. Run make .init-k8s first." >&2
  exit 1
fi

k3s_kubectl -n forgejo rollout status deployment/forgejo --timeout=180s >/dev/null

ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  if k3s_kubectl -n forgejo exec deploy/forgejo -- wget --spider -q http://127.0.0.1:3000/ >/dev/null 2>&1; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "Forgejo not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

AUTHENTIK_FORGEJO_CLIENT_SECRET_RESOLVED="${KOSMOS_SECRET_AUTHENTIK_FORGEJO_CLIENT_SECRET:-${AUTHENTIK_FORGEJO_CLIENT_SECRET}}"

source_ids="$(
  k3s_kubectl -n forgejo exec deploy/forgejo -- \
    forgejo admin auth list --config "${FORGEJO_CONFIG}" \
  | awk -F'\t' -v target="${AUTH_SOURCE_NAME}" 'NR>1 && $2==target {print $1}'
)"

if [[ -n "${source_ids}" ]]; then
  while IFS= read -r source_id; do
    [[ -z "${source_id}" ]] && continue
    k3s_kubectl -n forgejo exec deploy/forgejo -- \
      forgejo admin auth delete --config "${FORGEJO_CONFIG}" --id "${source_id}" >/dev/null
  done <<< "${source_ids}"
fi

k3s_kubectl -n forgejo exec deploy/forgejo -- \
  forgejo admin auth add-oauth \
  --config "${FORGEJO_CONFIG}" \
  --name "${AUTH_SOURCE_NAME}" \
  --provider openidConnect \
  --key "${AUTHENTIK_FORGEJO_CLIENT_ID}" \
  --secret "${AUTHENTIK_FORGEJO_CLIENT_SECRET_RESOLVED}" \
  --auto-discover-url "${DISCOVERY_URL}" \
  --scopes openid \
  --scopes profile \
  --scopes email >/dev/null

echo "Forgejo Authentik OIDC source configured."
