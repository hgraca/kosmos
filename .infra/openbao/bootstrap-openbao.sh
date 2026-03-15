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

AUTHENTIK_OPENBAO_CLIENT_ID="${AUTHENTIK_OPENBAO_CLIENT_ID:-kosmos-openbao-client}"
AUTHENTIK_OPENBAO_CLIENT_SECRET="${AUTHENTIK_OPENBAO_CLIENT_SECRET:-}"

OIDC_DISCOVERY_CA_PEM=""
if command -v mkcert >/dev/null 2>&1; then
  mkcert_caroot="$(mkcert -CAROOT 2>/dev/null || true)"
  if [[ -n "${mkcert_caroot}" && -f "${mkcert_caroot}/rootCA.pem" ]]; then
    OIDC_DISCOVERY_CA_PEM="$(cat "${mkcert_caroot}/rootCA.pem")"
  fi
fi

required_vars=(
  STORAGE_PATH
  AUTHENTIK_OPENBAO_CLIENT_ID
  AUTHENTIK_OPENBAO_CLIENT_SECRET
)

for var_name in "${required_vars[@]}"; do
  if [[ -z "${!var_name:-}" ]]; then
    echo "${var_name} must be set in .env" >&2
    exit 1
  fi
done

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

bootstrap_dir="${STORAGE_PATH}/openbao"
mkdir -p "${bootstrap_dir}"
chmod 700 "${bootstrap_dir}" || true

token_file="${bootstrap_dir}/root-token"
unseal_file="${bootstrap_dir}/unseal-key"

bao_cmd() {
  k3s_kubectl -n openbao exec deploy/openbao -- \
    env BAO_ADDR="http://127.0.0.1:8200" bao "$@"
}

ATTEMPTS=60
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  set +e
  status_json="$(bao_cmd status -format=json 2>/dev/null)"
  status=$?
  set -e
  if [[ -n "${status_json}" ]]; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "OpenBao not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

initialized="$(python - <<'PY' "${status_json}"
import json
import sys

payload = json.loads(sys.argv[1])
print("1" if payload.get("initialized") else "0")
PY
)"

if [[ "${initialized}" != "1" ]]; then
  init_json="$(bao_cmd operator init -format=json -key-shares=1 -key-threshold=1)"
  python - <<'PY' "${init_json}" "${token_file}" "${unseal_file}"
import json
import pathlib
import sys

payload = json.loads(sys.argv[1])
pathlib.Path(sys.argv[2]).write_text(payload["root_token"] + "\n")
pathlib.Path(sys.argv[3]).write_text(payload["unseal_keys_b64"][0] + "\n")
PY
  chmod 600 "${token_file}" "${unseal_file}" || true
fi

if [[ ! -s "${token_file}" || ! -s "${unseal_file}" ]]; then
  echo "Missing OpenBao bootstrap artifacts in ${bootstrap_dir}" >&2
  exit 1
fi

unseal_key="$(tr -d '\n' < "${unseal_file}")"
root_token="$(tr -d '\n' < "${token_file}")"

set +e
status_json="$(bao_cmd status -format=json 2>/dev/null)"
status=$?
set -e
if [[ ${status} -ne 0 && -z "${status_json}" ]]; then
  echo "Failed to read OpenBao status." >&2
  exit 1
fi
sealed="$(python - <<'PY' "${status_json}"
import json
import sys

payload = json.loads(sys.argv[1])
print("1" if payload.get("sealed") else "0")
PY
)"

if [[ "${sealed}" == "1" ]]; then
  bao_cmd operator unseal "${unseal_key}" >/dev/null
fi

authed_bao_cmd() {
  k3s_kubectl -n openbao exec deploy/openbao -- \
    env BAO_ADDR="http://127.0.0.1:8200" BAO_TOKEN="${root_token}" bao "$@"
}

authed_bao_cmd_retry() {
  local output=""
  local status=0
  local attempt=0

  for ((attempt=1; attempt<=30; attempt++)); do
    set +e
    output="$(authed_bao_cmd "$@" 2>&1)"
    status=$?
    set -e

    if [[ ${status} -eq 0 ]]; then
      printf '%s' "${output}"
      return 0
    fi

    if echo "${output}" | grep -qiE "local node not active but active cluster node not found|error checking oidc discovery URL|connection refused|no such host|TLS handshake timeout|i/o timeout"; then
      sleep 2
      continue
    fi

    echo "${output}" >&2
    return ${status}
  done

  echo "${output}" >&2
  return 1
}

auth_list_json="$(authed_bao_cmd_retry auth list -format=json)"
if ! python - <<'PY' "${auth_list_json}"
import json
import sys

payload = json.loads(sys.argv[1])
sys.exit(0 if "oidc/" in payload else 1)
PY
then
  authed_bao_cmd_retry auth enable oidc >/dev/null
fi

oidc_config_args=(
  write
  auth/oidc/config
  "oidc_discovery_url=https://authentik.kosmos.local/application/o/kosmos-openbao/"
  "oidc_client_id=${AUTHENTIK_OPENBAO_CLIENT_ID}"
  "oidc_client_secret=${AUTHENTIK_OPENBAO_CLIENT_SECRET}"
  "default_role=reader"
)

if [[ -n "${OIDC_DISCOVERY_CA_PEM}" ]]; then
  oidc_config_args+=("oidc_discovery_ca_pem=${OIDC_DISCOVERY_CA_PEM}")
fi

authed_bao_cmd_retry "${oidc_config_args[@]}" >/dev/null

authed_bao_cmd_retry write auth/oidc/role/reader \
  bound_audiences="${AUTHENTIK_OPENBAO_CLIENT_ID}" \
  allowed_redirect_uris="https://openbao.kosmos.local/ui/vault/auth/oidc/oidc/callback" \
  allowed_redirect_uris="https://openbao.kosmos.local/sso-callback" \
  allowed_redirect_uris="https://openbao.kosmos.local/oidc/callback" \
  allowed_redirect_uris="http://localhost:8250/oidc/callback" \
  user_claim="sub" \
  policies="default" \
  oidc_scopes="openid,profile,email" >/dev/null

bash "${ROOT_DIR}/.infra/openbao/sync-compose-secrets.sh"

echo "OpenBao bootstrap and OIDC configuration ensured."
