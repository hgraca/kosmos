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

# Generate bcrypt hash for the password.
# Tries htpasswd first; falls back to Python bcrypt module (available via pip install bcrypt).
bcrypt_hash() {
    local user="$1"
    local pass="$2"
    if command -v htpasswd >/dev/null 2>&1; then
        htpasswd -nbBC 10 "$user" "$pass"
    else
        local hash
        hash="$(GARAGE_WEBUI_AUTH_USER="$user" GARAGE_WEBUI_AUTH_PASSWORD="$pass" python3 -c "
import os, bcrypt
user = os.environ['GARAGE_WEBUI_AUTH_USER']
password = os.environ['GARAGE_WEBUI_AUTH_PASSWORD']
hashed = bcrypt.hashpw(password.encode(), bcrypt.gensalt(rounds=10)).decode()
print(f'{user}:{hashed}')
")" || { echo "Neither htpasswd nor Python bcrypt is available. Install apache2-utils or run: pip install bcrypt" >&2; exit 1; }
        printf '%s\n' "$hash"
    fi
}

HTPASSWD_STRING="$(bcrypt_hash "${GARAGE_WEBUI_AUTH_USER}" "${GARAGE_WEBUI_AUTH_PASSWORD}")"

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic garage-webui-credentials --from-literal=auth-user-pass="${HTPASSWD_STRING}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Garage Web UI secrets"
