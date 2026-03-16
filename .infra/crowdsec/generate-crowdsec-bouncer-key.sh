#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing .env at ${ENV_FILE}" >&2
  exit 1
fi

set -a
source "${ENV_FILE}"
set +a

if grep -q '^CROWDSEC_BOUNCER_API_KEY=' "${ENV_FILE}"; then
  if grep -q '^CROWDSEC_BOUNCER_API_KEY=[^[:space:]]' "${ENV_FILE}"; then
    echo "CROWDSEC_BOUNCER_API_KEY already set in .env, nothing to do."
    exit 0
  fi
fi

KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"
KUBECTL="docker run --rm --network host --add-host localhost2:127.0.0.1 -v ${KUBECONFIG_PATH}:/kubeconfig:ro ${K3D_IMAGE} kubectl --kubeconfig /kubeconfig"

CROWDSEC_POD=""
for ((i=1; i<=30; i++)); do
  CROWDSEC_POD="$(${KUBECTL} get pod -n crowdsec -l app=crowdsec -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [[ -n "${CROWDSEC_POD}" ]]; then
    break
  fi
  sleep 2
done

if [[ -z "${CROWDSEC_POD}" ]]; then
  echo "ERROR: CrowdSec pod not found in k3s." >&2
  exit 1
fi

KEY=""
ATTEMPTS=30
SLEEP_SECONDS=2
for ((i=1; i<=ATTEMPTS; i++)); do
  set +e
  OUTPUT="$(${KUBECTL} exec -n crowdsec "${CROWDSEC_POD}" -- cscli bouncers add traefik-bouncer -o raw 2>&1)"
  STATUS=$?
  set -e
  if [[ ${STATUS} -eq 0 && -n "${OUTPUT}" ]]; then
    KEY="$(printf '%s\n' "${OUTPUT}" | tail -n 1 | tr -d '\r')"
    break
  fi
  if echo "${OUTPUT}" | grep -q "already exists"; then
    ${KUBECTL} exec -n crowdsec "${CROWDSEC_POD}" -- cscli bouncers delete traefik-bouncer >/dev/null 2>&1 || true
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
