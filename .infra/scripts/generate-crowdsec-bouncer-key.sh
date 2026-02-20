#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
COMPOSE_FILE="${ROOT_DIR}/.infra/docker-compose.yml"
ENV_FILE="${ROOT_DIR}/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

if grep -q '^CROWDSEC_BOUNCER_API_KEY=' "${ENV_FILE}"; then
  if grep -q '^CROWDSEC_BOUNCER_API_KEY=[^[:space:]]' "${ENV_FILE}"; then
    echo "CROWDSEC_BOUNCER_API_KEY already set in .env, nothing to do."
    exit 0
  fi
fi

if [[ -n "${CROWDSEC_BOUNCER_API_KEY:-}" ]]; then
  echo "CROWDSEC_BOUNCER_API_KEY already set in environment, nothing to do."
  exit 0
fi

docker compose -f "${COMPOSE_FILE}" up -d crowdsec >/dev/null

KEY="$(docker compose -f "${COMPOSE_FILE}" exec -T crowdsec cscli bouncers add traefik-bouncer -o raw)"
if [[ -z "${KEY}" ]]; then
  echo "Failed to generate CrowdSec bouncer key." >&2
  exit 1
fi

if grep -q '^CROWDSEC_BOUNCER_API_KEY=' "${ENV_FILE}"; then
  sed -i "s/^CROWDSEC_BOUNCER_API_KEY=.*/CROWDSEC_BOUNCER_API_KEY=${KEY}/" "${ENV_FILE}"
else
  printf '\nCROWDSEC_BOUNCER_API_KEY=%s\n' "${KEY}" >> "${ENV_FILE}"
fi

echo "CROWDSEC_BOUNCER_API_KEY saved to .env"
