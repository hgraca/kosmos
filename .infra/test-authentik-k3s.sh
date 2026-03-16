#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source .env

if [[ -z "${STORAGE_PATH:-}" ]]; then
  echo "ERROR: STORAGE_PATH must be set in .env" >&2
  exit 1
fi


bash .infra/authentik/bootstrap-sso.sh

TRAEFIK_APP_IP="127.0.0.2"
