#!/usr/bin/env bash
# The Traefik dashboard sits behind HTTP basic auth: it is a debugging surface,
# not a user one, and a browser prompt needs no redirect machinery.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
USER="${TRAEFIK_DASHBOARD_USER:-admin}"

# Development runs on guessable credentials: password equals username.
if [ "${KOSMOS_ENV:-local}" = "local" ]; then
    PASSWORD="${TRAEFIK_DASHBOARD_PASSWORD:-${USER}}"
else
    PASSWORD="${TRAEFIK_DASHBOARD_PASSWORD:-}"
    if [ -z "${PASSWORD}" ]; then
        echo "TRAEFIK_DASHBOARD_PASSWORD must be set in .env outside development" >&2
        exit 1
    fi
    # shellcheck source=src/scripts/template-secrets.sh
    . src/scripts/template-secrets.sh
    refuse_template_secret TRAEFIK_DASHBOARD_PASSWORD || exit 1
fi

bcrypt_hash() {
    local user="$1" pass="$2" hash
    if command -v htpasswd >/dev/null 2>&1; then
        htpasswd -nbBC 10 "$user" "$pass"
        return
    fi
    hash="$(U="$user" P="$pass" python3 -c "
import os, bcrypt
print(f\"{os.environ['U']}:{bcrypt.hashpw(os.environ['P'].encode(), bcrypt.gensalt(rounds=10)).decode()}\")
" 2>/dev/null)" || hash=""
    if [ -z "$hash" ] && command -v docker >/dev/null 2>&1; then
        hash="$(docker run --rm httpd:2.4-alpine htpasswd -nbBC 10 "$user" "$pass" 2>/dev/null)" || hash=""
    fi
    if [ -z "$hash" ]; then
        echo "Cannot hash the password: need htpasswd, python3-bcrypt or docker" >&2
        exit 1
    fi
    printf '%s\n' "$hash"
}

# kube-system: Traefik resolves a middleware's secret in the route's namespace.
kubectl --kubeconfig ".kube/config" -n kube-system create secret generic traefik-dashboard-basic-auth \
    --from-literal=users="$(bcrypt_hash "${USER}" "${PASSWORD}")" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added the Traefik dashboard credentials (user: ${USER})"
