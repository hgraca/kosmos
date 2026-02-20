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

docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d crowdsec >/dev/null

KEY=""
ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  set +e
  OUTPUT="$(docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T crowdsec cscli bouncers add traefik-bouncer -o raw)"
  STATUS=$?
  set -e
  if [[ ${STATUS} -eq 0 && -n "${OUTPUT}" ]]; then
    KEY="$(printf '%s\n' "${OUTPUT}" | tail -n 1 | tr -d '\r')"
    break
  fi
  if echo "${OUTPUT}" | grep -q "already exists"; then
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" exec -T crowdsec cscli bouncers delete traefik-bouncer >/dev/null 2>&1 || true
    continue
  fi
  if echo "${OUTPUT}" | grep -qi "failed to connect to database\\|create.*table.*already exists\\|connection refused"; then
    sleep "${SLEEP_SECONDS}"
    continue
  fi
  sleep "${SLEEP_SECONDS}"
done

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
