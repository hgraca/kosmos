#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ -z "${GARAGE_WEBUI_AUTH_USER:-}" ]; then
    echo "GARAGE_WEBUI_AUTH_USER must be set in .env" >&2
    exit 1
fi

if [ -z "${GARAGE_WEBUI_AUTH_PASSWORD:-}" ]; then
    echo "GARAGE_WEBUI_AUTH_PASSWORD must be set in .env" >&2
    exit 1
fi

command -v htpasswd >/dev/null 2>&1 || { echo "htpasswd is required but not found. Install apache2-utils." >&2; exit 1; }

HTPASSWD_STRING="$(htpasswd -nbBC 10 "${GARAGE_WEBUI_AUTH_USER}" "${GARAGE_WEBUI_AUTH_PASSWORD}")"

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic garage-webui-credentials --from-literal=auth-user-pass="${HTPASSWD_STRING}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Garage Web UI secrets"
