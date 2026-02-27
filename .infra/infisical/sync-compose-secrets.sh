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

if [[ -z "${STORAGE_PATH:-}" ]]; then
  echo "STORAGE_PATH must be set in .env" >&2
  exit 1
fi

bootstrap_dir="${STORAGE_PATH}/infisical"
mkdir -p "${bootstrap_dir}"

token_file="${bootstrap_dir}/bootstrap-token"
project_id_file="${bootstrap_dir}/project-id"
runtime_env_file="${bootstrap_dir}/compose.runtime.env"

if [[ ! -s "${token_file}" ]]; then
  echo "Missing Infisical bootstrap token at ${token_file}" >&2
  exit 1
fi

bootstrap_token="$(tr -d '\n' < "${token_file}")"
project_slug="${INFISICAL_PROJECT_SLUG:-kosmos}"
project_name="${INFISICAL_PROJECT_NAME:-Kosmos}"
environment_slug="${INFISICAL_ENV_SLUG:-dev}"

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

project_body="$(mktemp)"
project_code=$(curl --silent --show-error --insecure --output "${project_body}" --write-out "%{http_code}" \
  --connect-timeout 5 --max-time 20 \
  -H "Authorization: Bearer ${bootstrap_token}" \
  "https://infisical.kosmos.local/api/v1/projects/slug/${project_slug}" || true)

if [[ "${project_code}" -eq 404 ]]; then
  create_payload=$(python - <<'PY'
import json
import os
print(json.dumps({
  "projectName": os.environ.get("INFISICAL_PROJECT_NAME", "Kosmos"),
  "slug": os.environ.get("INFISICAL_PROJECT_SLUG", "kosmos"),
  "type": "secret-manager"
}))
PY
)
  create_body="$(mktemp)"
  create_code=$(curl --silent --show-error --insecure --output "${create_body}" --write-out "%{http_code}" \
    --connect-timeout 5 --max-time 20 \
    -X POST \
    -H "Authorization: Bearer ${bootstrap_token}" \
    -H "Content-Type: application/json" \
    -d "${create_payload}" \
    "https://infisical.kosmos.local/api/v1/projects" || true)
  if [[ "${create_code}" -lt 200 || "${create_code}" -ge 300 ]]; then
    echo "Failed to create Infisical project '${project_slug}' (HTTP ${create_code})" >&2
    cat "${create_body}" >&2
    rm -f "${project_body}" "${create_body}"
    exit 1
  fi
  rm -f "${project_body}"
  project_body="${create_body}"
elif [[ "${project_code}" -lt 200 || "${project_code}" -ge 300 ]]; then
  echo "Failed to fetch Infisical project '${project_slug}' (HTTP ${project_code})" >&2
  cat "${project_body}" >&2
  rm -f "${project_body}"
  exit 1
fi

project_id="$(python - <<'PY' "${project_body}"
import json
import pathlib
import sys

payload = json.loads(pathlib.Path(sys.argv[1]).read_text())
if isinstance(payload, dict) and "project" in payload:
    print(payload["project"]["id"])
else:
    print(payload["id"])
PY
)"
rm -f "${project_body}"

if [[ -z "${project_id}" ]]; then
  echo "Infisical project id is empty for slug '${project_slug}'" >&2
  exit 1
fi
printf '%s\n' "${project_id}" > "${project_id_file}"

project_details_file="$(mktemp)"
project_details_code=$(curl --silent --show-error --insecure --output "${project_details_file}" --write-out "%{http_code}" \
  --connect-timeout 5 --max-time 20 \
  -H "Authorization: Bearer ${bootstrap_token}" \
  "https://infisical.kosmos.local/api/v1/projects/slug/${project_slug}" || true)

if [[ "${project_details_code}" -lt 200 || "${project_details_code}" -ge 300 ]]; then
  echo "Failed to load project details for '${project_slug}' (HTTP ${project_details_code})" >&2
  cat "${project_details_file}" >&2
  rm -f "${project_details_file}"
  exit 1
fi

env_exists="$(python - <<'PY' "${project_details_file}" "${environment_slug}"
import json
import pathlib
import sys

payload = json.loads(pathlib.Path(sys.argv[1]).read_text())
target = sys.argv[2]
for env in payload.get("environments", []):
    if env.get("slug") == target:
        print("1")
        break
else:
    print("0")
PY
)"
rm -f "${project_details_file}"

if [[ "${env_exists}" != "1" ]]; then
  env_payload=$(python - <<'PY' "${environment_slug}"
import json
import sys

slug = sys.argv[1]
print(json.dumps({
  "name": slug.capitalize(),
  "slug": slug,
  "position": 1
}))
PY
)
  env_create_body="$(mktemp)"
  env_create_code=$(curl --silent --show-error --insecure --output "${env_create_body}" --write-out "%{http_code}" \
    --connect-timeout 5 --max-time 20 \
    -X POST \
    -H "Authorization: Bearer ${bootstrap_token}" \
    -H "Content-Type: application/json" \
    -d "${env_payload}" \
    "https://infisical.kosmos.local/api/v1/projects/${project_id}/environments" || true)
  if [[ "${env_create_code}" -lt 200 || "${env_create_code}" -ge 300 ]]; then
    echo "Failed to create environment '${environment_slug}' (HTTP ${env_create_code})" >&2
    cat "${env_create_body}" >&2
    rm -f "${env_create_body}"
    exit 1
  fi
  rm -f "${env_create_body}"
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
  AUTHENTIK_INFISICAL_CLIENT_SECRET
  FORGEJO_DB_PASSWORD
  FORGEJO_SECRET_KEY
  MAILPIT_UI_PASSWORD
  MAILPIT_SMTP_PASSWORD
  INFISICAL_DB_PASSWORD
  INFISICAL_ENCRYPTION_KEY
  INFISICAL_AUTH_SECRET
  INFISICAL_ADMIN_PASSWORD
)

for secret_name in "${secrets_to_sync[@]}"; do
  secret_value="${!secret_name:-}"
  if [[ -z "${secret_value}" ]]; then
    continue
  fi

  payload="$(python - <<'PY' "${project_id}" "${environment_slug}" "${secret_value}"
import json
import sys

print(json.dumps({
  "projectId": sys.argv[1],
  "environment": sys.argv[2],
  "secretPath": "/",
  "secretValue": sys.argv[3]
}))
PY
)"

  update_body="$(mktemp)"
  update_code=$(curl --silent --show-error --insecure --output "${update_body}" --write-out "%{http_code}" \
    --connect-timeout 5 --max-time 20 \
    -X PATCH \
    -H "Authorization: Bearer ${bootstrap_token}" \
    -H "Content-Type: application/json" \
    -d "${payload}" \
    "https://infisical.kosmos.local/api/v4/secrets/${secret_name}" || true)

  if [[ "${update_code}" -eq 404 ]]; then
    create_body="$(mktemp)"
    create_code=$(curl --silent --show-error --insecure --output "${create_body}" --write-out "%{http_code}" \
      --connect-timeout 5 --max-time 20 \
      -X POST \
      -H "Authorization: Bearer ${bootstrap_token}" \
      -H "Content-Type: application/json" \
      -d "${payload}" \
      "https://infisical.kosmos.local/api/v4/secrets/${secret_name}" || true)
    if [[ "${create_code}" -lt 200 || "${create_code}" -ge 300 ]]; then
      echo "Failed to create secret '${secret_name}' (HTTP ${create_code})" >&2
      cat "${create_body}" >&2
      rm -f "${update_body}" "${create_body}"
      exit 1
    fi
    rm -f "${create_body}"
  elif [[ "${update_code}" -lt 200 || "${update_code}" -ge 300 ]]; then
    echo "Failed to update secret '${secret_name}' (HTTP ${update_code})" >&2
    cat "${update_body}" >&2
    rm -f "${update_body}"
    exit 1
  fi

  rm -f "${update_body}"
done

secrets_body="$(mktemp)"
secrets_code=$(curl --silent --show-error --insecure --output "${secrets_body}" --write-out "%{http_code}" \
  --connect-timeout 5 --max-time 20 \
  -H "Authorization: Bearer ${bootstrap_token}" \
  "https://infisical.kosmos.local/api/v4/secrets?projectId=${project_id}&environment=${environment_slug}&secretPath=/&viewSecretValue=true&includeImports=false" || true)

if [[ "${secrets_code}" -lt 200 || "${secrets_code}" -ge 300 ]]; then
  echo "Failed to list secrets from Infisical (HTTP ${secrets_code})" >&2
  cat "${secrets_body}" >&2
  rm -f "${secrets_body}"
  exit 1
fi

python - <<'PY' "${secrets_body}" "${runtime_env_file}"
import json
import pathlib
import sys

mapping = {
    "POSTGRES_PASSWORD": "KOSMOS_SECRET_POSTGRES_PASSWORD",
    "REDIS_PASSWORD": "KOSMOS_SECRET_REDIS_PASSWORD",
    "NEXTCLOUD_DB_PASSWORD": "KOSMOS_SECRET_NEXTCLOUD_DB_PASSWORD",
    "NEXTCLOUD_ADMIN_PASSWORD": "KOSMOS_SECRET_NEXTCLOUD_ADMIN_PASSWORD",
    "MINIO_ROOT_PASSWORD": "KOSMOS_SECRET_MINIO_ROOT_PASSWORD",
    "AUTHENTIK_SECRET_KEY": "KOSMOS_SECRET_AUTHENTIK_SECRET_KEY",
    "AUTHENTIK_DB_PASSWORD": "KOSMOS_SECRET_AUTHENTIK_DB_PASSWORD",
    "AUTHENTIK_BOOTSTRAP_PASSWORD": "KOSMOS_SECRET_AUTHENTIK_BOOTSTRAP_PASSWORD",
    "KOSMOS_SSO_PASSWORD": "KOSMOS_SECRET_KOSMOS_SSO_PASSWORD",
    "AUTHENTIK_FORGEJO_CLIENT_SECRET": "KOSMOS_SECRET_AUTHENTIK_FORGEJO_CLIENT_SECRET",
    "AUTHENTIK_NEXTCLOUD_CLIENT_SECRET": "KOSMOS_SECRET_AUTHENTIK_NEXTCLOUD_CLIENT_SECRET",
    "AUTHENTIK_MINIO_CLIENT_SECRET": "KOSMOS_SECRET_AUTHENTIK_MINIO_CLIENT_SECRET",
    "AUTHENTIK_INFISICAL_CLIENT_SECRET": "KOSMOS_SECRET_AUTHENTIK_INFISICAL_CLIENT_SECRET",
    "FORGEJO_DB_PASSWORD": "KOSMOS_SECRET_FORGEJO_DB_PASSWORD",
    "FORGEJO_SECRET_KEY": "KOSMOS_SECRET_FORGEJO_SECRET_KEY",
    "MAILPIT_UI_PASSWORD": "KOSMOS_SECRET_MAILPIT_UI_PASSWORD",
    "MAILPIT_SMTP_PASSWORD": "KOSMOS_SECRET_MAILPIT_SMTP_PASSWORD",
    "INFISICAL_DB_PASSWORD": "KOSMOS_SECRET_INFISICAL_DB_PASSWORD",
    "INFISICAL_ENCRYPTION_KEY": "KOSMOS_SECRET_INFISICAL_ENCRYPTION_KEY",
    "INFISICAL_AUTH_SECRET": "KOSMOS_SECRET_INFISICAL_AUTH_SECRET",
    "INFISICAL_ADMIN_PASSWORD": "KOSMOS_SECRET_INFISICAL_ADMIN_PASSWORD",
}

payload = json.loads(pathlib.Path(sys.argv[1]).read_text())
target = pathlib.Path(sys.argv[2])
secret_values = {}
for item in payload.get("secrets", []):
    key = item.get("secretKey")
    value = item.get("secretValue")
    if key in mapping and value is not None:
        secret_values[mapping[key]] = str(value).replace("\n", "\\n")

lines = ["# Generated from Infisical. Do not edit manually."]
for key in sorted(secret_values.keys()):
    lines.append(f"{key}={secret_values[key]}")
target.write_text("\n".join(lines) + "\n")
PY

rm -f "${secrets_body}"
chmod 600 "${runtime_env_file}" || true

echo "Infisical compose runtime secrets synced to ${runtime_env_file}."
