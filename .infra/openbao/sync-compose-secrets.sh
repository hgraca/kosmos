#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

if [[ -z "${STORAGE_PATH:-}" ]]; then
  echo "STORAGE_PATH must be set in .env" >&2
  exit 1
fi

bootstrap_dir="${STORAGE_PATH}/openbao"
mkdir -p "${bootstrap_dir}"
runtime_env_file="${bootstrap_dir}/compose.runtime.env"
token_file="${bootstrap_dir}/root-token"

if [[ ! -s "${token_file}" ]]; then
  echo "Missing OpenBao root token at ${token_file}" >&2
  exit 1
fi

root_token="$(tr -d '\n' < "${token_file}")"

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

k3s_kubectl() {
  docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig "$@"
}

if ! k3s_kubectl -n openbao get deployment openbao >/dev/null 2>&1; then
  echo "OpenBao k3s deployment is missing. Run make .init-k8s first." >&2
  exit 1
fi

k3s_kubectl -n openbao rollout status deployment/openbao --timeout=180s >/dev/null

bao_cmd() {
  k3s_kubectl -n openbao exec deploy/openbao -- \
    env BAO_ADDR="http://127.0.0.1:8200" BAO_TOKEN="${root_token}" bao "$@"
}

set +e
auth_list_json="$(bao_cmd auth list -format=json 2>/dev/null)"
status=$?
set -e
if [[ ${status} -ne 0 || -z "${auth_list_json}" ]]; then
  echo "OpenBao is not ready for secret sync." >&2
  exit 1
fi

set +e
secrets_list_json="$(bao_cmd secrets list -format=json 2>/dev/null)"
status=$?
set -e
if [[ ${status} -ne 0 || -z "${secrets_list_json}" ]]; then
  echo "Failed to list OpenBao secret engines." >&2
  exit 1
fi

if ! python - <<'PY' "${secrets_list_json}"
import json
import sys

payload = json.loads(sys.argv[1])
sys.exit(0 if "secret/" in payload else 1)
PY
then
  bao_cmd secrets enable -path=secret kv-v2 >/dev/null
fi

secrets_to_sync=(
  POSTGRES_PASSWORD
  REDIS_PASSWORD
  NEXTCLOUD_DB_PASSWORD
  NEXTCLOUD_ADMIN_PASSWORD
  MINIO_ROOT_PASSWORD
  AUTHENTIK_SECRET_KEY
  AUTHENTIK_DB_PASSWORD
  AUTHENTIK_BOOTSTRAP_PASSWORD
  KOSMOS_SSO_PASSWORD
  AUTHENTIK_FORGEJO_CLIENT_SECRET
  AUTHENTIK_NEXTCLOUD_CLIENT_SECRET
  AUTHENTIK_MINIO_CLIENT_SECRET
  AUTHENTIK_OPENBAO_CLIENT_SECRET
  FORGEJO_DB_PASSWORD
  FORGEJO_SECRET_KEY
  MAILPIT_UI_PASSWORD
  MAILPIT_SMTP_PASSWORD
  OPENBAO_DB_PASSWORD
)

for secret_name in "${secrets_to_sync[@]}"; do
  secret_value="${!secret_name:-}"
  if [[ -z "${secret_value}" ]]; then
    continue
  fi

  bao_cmd kv put -mount=secret "kosmos/${secret_name}" value="${secret_value}" >/dev/null
done

python - <<'PY' "${runtime_env_file}"
import pathlib
import sys

header = "# Generated from OpenBao. Do not edit manually.\n"
pathlib.Path(sys.argv[1]).write_text(header)
PY

declare -A runtime_mapping=(
  [POSTGRES_PASSWORD]=KOSMOS_SECRET_POSTGRES_PASSWORD
  [REDIS_PASSWORD]=KOSMOS_SECRET_REDIS_PASSWORD
  [NEXTCLOUD_DB_PASSWORD]=KOSMOS_SECRET_NEXTCLOUD_DB_PASSWORD
  [NEXTCLOUD_ADMIN_PASSWORD]=KOSMOS_SECRET_NEXTCLOUD_ADMIN_PASSWORD
  [MINIO_ROOT_PASSWORD]=KOSMOS_SECRET_MINIO_ROOT_PASSWORD
  [AUTHENTIK_SECRET_KEY]=KOSMOS_SECRET_AUTHENTIK_SECRET_KEY
  [AUTHENTIK_DB_PASSWORD]=KOSMOS_SECRET_AUTHENTIK_DB_PASSWORD
  [AUTHENTIK_BOOTSTRAP_PASSWORD]=KOSMOS_SECRET_AUTHENTIK_BOOTSTRAP_PASSWORD
  [KOSMOS_SSO_PASSWORD]=KOSMOS_SECRET_KOSMOS_SSO_PASSWORD
  [AUTHENTIK_FORGEJO_CLIENT_SECRET]=KOSMOS_SECRET_AUTHENTIK_FORGEJO_CLIENT_SECRET
  [AUTHENTIK_NEXTCLOUD_CLIENT_SECRET]=KOSMOS_SECRET_AUTHENTIK_NEXTCLOUD_CLIENT_SECRET
  [AUTHENTIK_MINIO_CLIENT_SECRET]=KOSMOS_SECRET_AUTHENTIK_MINIO_CLIENT_SECRET
  [AUTHENTIK_OPENBAO_CLIENT_SECRET]=KOSMOS_SECRET_AUTHENTIK_OPENBAO_CLIENT_SECRET
  [FORGEJO_DB_PASSWORD]=KOSMOS_SECRET_FORGEJO_DB_PASSWORD
  [FORGEJO_SECRET_KEY]=KOSMOS_SECRET_FORGEJO_SECRET_KEY
  [MAILPIT_UI_PASSWORD]=KOSMOS_SECRET_MAILPIT_UI_PASSWORD
  [MAILPIT_SMTP_PASSWORD]=KOSMOS_SECRET_MAILPIT_SMTP_PASSWORD
  [OPENBAO_DB_PASSWORD]=KOSMOS_SECRET_OPENBAO_DB_PASSWORD
)

for source_key in "${!runtime_mapping[@]}"; do
  set +e
  secret_json="$(bao_cmd kv get -mount=secret -format=json "kosmos/${source_key}" 2>/dev/null)"
  status=$?
  set -e
  if [[ ${status} -ne 0 || -z "${secret_json}" ]]; then
    continue
  fi

  secret_value="$(python - <<'PY' "${secret_json}"
import json
import sys

payload = json.loads(sys.argv[1])
value = payload.get("data", {}).get("data", {}).get("value")
if value is None:
    sys.exit(1)
print(str(value).replace("\n", "\\n"))
PY
  )"

  printf '%s=%s\n' "${runtime_mapping[${source_key}]}" "${secret_value}" >> "${runtime_env_file}"
done

chmod 600 "${runtime_env_file}" || true

echo "OpenBao compose runtime secrets synced to ${runtime_env_file}."
