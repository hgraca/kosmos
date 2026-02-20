#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
  exit 0
fi

if ! grep -q '^CROWDSEC_BOUNCER_API_KEY=' "${ENV_FILE}"; then
  exit 0
fi

sed -i '/^CROWDSEC_BOUNCER_API_KEY=/d' "${ENV_FILE}"
