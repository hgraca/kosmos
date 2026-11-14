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

# Generate a bcrypt hash for the password. htpasswd is the cheapest path, the
# Python module is next, and a throwaway container is the fallback that keeps the
# apply working on a machine with neither installed.
bcrypt_hash() {
    local user="$1"
    local pass="$2"
    if command -v htpasswd >/dev/null 2>&1; then
        htpasswd -nbBC 10 "$user" "$pass"
        return
    fi

    local hash
    hash="$(GARAGE_WEBUI_AUTH_USER="$user" GARAGE_WEBUI_AUTH_PASSWORD="$pass" python3 -c "
import os, bcrypt
user = os.environ['GARAGE_WEBUI_AUTH_USER']
password = os.environ['GARAGE_WEBUI_AUTH_PASSWORD']
hashed = bcrypt.hashpw(password.encode(), bcrypt.gensalt(rounds=10)).decode()
print(f'{user}:{hashed}')
" 2>/dev/null)" || hash=""

    if [ -z "$hash" ] && command -v docker >/dev/null 2>&1; then
        hash="$(docker run --rm httpd:2.4-alpine htpasswd -nbBC 10 "$user" "$pass" 2>/dev/null)" || hash=""
    fi

    if [ -z "$hash" ]; then
        echo "Cannot hash the password: install apache2-utils (htpasswd), python3-bcrypt, or docker" >&2
        exit 1
    fi
    printf '%s\n' "$hash"
}

HTPASSWD_STRING="$(bcrypt_hash "${GARAGE_WEBUI_AUTH_USER}" "${GARAGE_WEBUI_AUTH_PASSWORD}")"

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic garage-webui-credentials --from-literal=auth-user-pass="${HTPASSWD_STRING}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added Garage Web UI secrets"
