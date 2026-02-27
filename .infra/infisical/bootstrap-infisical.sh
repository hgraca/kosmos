#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${ENV_FILE}"
set +a

required_vars=(
  STORAGE_PATH
  INFISICAL_ADMIN_EMAIL
  INFISICAL_ADMIN_PASSWORD
  INFISICAL_ORGANIZATION_NAME
  AUTHENTIK_INFISICAL_CLIENT_ID
  AUTHENTIK_INFISICAL_CLIENT_SECRET
)

for var_name in "${required_vars[@]}"; do
  if [[ -z "${!var_name:-}" ]]; then
    echo "${var_name} must be set in .env" >&2
    exit 1
  fi
done

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d infisical >/dev/null

ATTEMPTS=60
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  code=$(curl --silent --show-error --insecure --output /dev/null --write-out "%{http_code}" \
    --connect-timeout 5 --max-time 15 "https://infisical.kosmos.local/api/status" || true)
  if [[ "${code}" -eq 200 ]]; then
    break
  fi
  sleep "${SLEEP_SECONDS}"
  if [[ $i -eq ${ATTEMPTS} ]]; then
    echo "Infisical not ready after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done

bootstrap_dir="${STORAGE_PATH}/infisical"
mkdir -p "${bootstrap_dir}"
token_file="${bootstrap_dir}/bootstrap-token"
org_id_file="${bootstrap_dir}/organization-id"

bootstrap_payload=$(python - <<'PY'
import json, os
print(json.dumps({
  "email": os.environ["INFISICAL_ADMIN_EMAIL"],
  "password": os.environ["INFISICAL_ADMIN_PASSWORD"],
  "organization": os.environ["INFISICAL_ORGANIZATION_NAME"],
}))
PY
)

bootstrap_body="$(mktemp)"
bootstrap_code=$(curl --silent --show-error --insecure --output "${bootstrap_body}" --write-out "%{http_code}" \
  --connect-timeout 5 --max-time 30 -X POST \
  -H "Content-Type: application/json" \
  -d "${bootstrap_payload}" \
  "https://infisical.kosmos.local/api/v1/admin/bootstrap" || true)

if [[ "${bootstrap_code}" -eq 200 ]]; then
  python - <<'PY' "${bootstrap_body}" "${token_file}" "${org_id_file}"
import json
import pathlib
import sys

payload = json.loads(pathlib.Path(sys.argv[1]).read_text())
pathlib.Path(sys.argv[2]).write_text(payload["identity"]["credentials"]["token"] + "\n")
pathlib.Path(sys.argv[3]).write_text(payload["organization"]["id"] + "\n")
PY
elif [[ "${bootstrap_code}" -eq 400 && -s "${token_file}" && -s "${org_id_file}" ]]; then
  true
else
  echo "Infisical bootstrap failed with HTTP ${bootstrap_code}" >&2
  cat "${bootstrap_body}" >&2
  rm -f "${bootstrap_body}"
  exit 1
fi
rm -f "${bootstrap_body}"

bootstrap_token="$(tr -d '\n' < "${token_file}")"
organization_id="$(tr -d '\n' < "${org_id_file}")"

oidc_payload=$(python - <<'PY' "${organization_id}"
import json
import os
import sys

print(json.dumps({
  "organizationId": sys.argv[1],
  "configurationType": "discoveryURL",
  "discoveryURL": "https://authentik.kosmos.local/application/o/kosmos-infisical/.well-known/openid-configuration",
  "clientId": os.environ["AUTHENTIK_INFISICAL_CLIENT_ID"],
  "clientSecret": os.environ["AUTHENTIK_INFISICAL_CLIENT_SECRET"],
  "isActive": True,
  "jwtSignatureAlgorithm": "RS256",
}))
PY
)

oidc_get_code=$(curl --silent --show-error --insecure --output /dev/null --write-out "%{http_code}" \
  --connect-timeout 5 --max-time 20 \
  -H "Authorization: Bearer ${bootstrap_token}" \
  "https://infisical.kosmos.local/api/v1/sso/oidc/config?organizationId=${organization_id}" || true)

oidc_method="POST"
if [[ "${oidc_get_code}" -eq 200 ]]; then
  oidc_method="PATCH"
fi

oidc_response_body="$(mktemp)"
oidc_code=$(curl --silent --show-error --insecure --output "${oidc_response_body}" --write-out "%{http_code}" \
  --connect-timeout 5 --max-time 20 -X "${oidc_method}" \
  -H "Authorization: Bearer ${bootstrap_token}" \
  -H "Content-Type: application/json" \
  -d "${oidc_payload}" \
  "https://infisical.kosmos.local/api/v1/sso/oidc/config" || true)

if [[ "${oidc_code}" -lt 200 || "${oidc_code}" -ge 300 ]]; then
  echo "Warning: Infisical OIDC settings could not be applied (HTTP ${oidc_code})." >&2
  cat "${oidc_response_body}" >&2
fi
rm -f "${oidc_response_body}"

bash "${ROOT_DIR}/.infra/infisical/sync-compose-secrets.sh"

echo "Infisical bootstrap and OIDC configuration ensured."
