#!/usr/bin/env bash
# The Traefik dashboard sits behind HTTP basic auth: it is a debugging surface,
# not a user one, and a browser prompt needs no redirect machinery.
#
# The CrowdSec bouncer key is minted here too: Traefik mounts it from a secret
# in its own namespace and the LAPI registers the same bouncer from the copy in
# talos-cloud. It is generated once and kept; a key change restarts both pods so the
# LAPI registers it and the bouncer rereads the mounted file.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"
USER="${TRAEFIK_DASHBOARD_USER:-admin}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

# Development runs on guessable credentials: password equals username.
if [ "$TALOS_CLOUD_ENV" = "local" ]; then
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

# The placeholder is the "generate and keep" signal in every environment: a
# stored key is reused, otherwise a real one is minted below.
bouncer_key="${CROWDSEC_BOUNCER_KEY:-}"
case "$bouncer_key" in
    CHANGE_ME_*) bouncer_key="" ;;
esac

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

# Returns 0 with the decoded value, or 1 when the secret or key is not there. An
# API error is neither: acting on an unreadable Secret would mint a new key.
read_secret_value() { # <namespace> <secret> <key>
    local raw
    raw="$("${KUBECTL[@]}" -n "$1" get secret "$2" \
        --ignore-not-found -o jsonpath="{.data.$3}")" || {
        echo "ERROR: could not read $2" >&2
        return 2
    }
    [ -n "$raw" ] || return 1
    printf '%s' "$raw" | base64 -d
}

# Either copy counts as the stored key: losing one Secret must not mint a new
# key the other side still holds.
stored_bouncer_key() {
    local key="" status=0
    key="$(read_secret_value kube-system crowdsec-bouncer-key BOUNCER_KEY_traefik)" || status=$?
    [ "$status" -eq 2 ] && return 2
    if [ "$status" -eq 0 ]; then
        printf '%s' "$key"
        return 0
    fi
    read_secret_value "$TALOS_CLOUD_NAMESPACE" crowdsec-keys BOUNCER_KEY_traefik
}

previous_key=""
if previous_key="$(stored_bouncer_key)"; then
    :
else
    status=$?
    [ "$status" -eq 1 ] || exit "$status"
    previous_key=""
fi

if [ -z "$bouncer_key" ]; then
    bouncer_key="$previous_key"
fi
[ -n "$bouncer_key" ] || bouncer_key="$(openssl rand -hex 32)"

# The marker records the key hash the pods were last restarted with. The
# Secrets are written on every run; a crash between the restarts and this marker
# makes the next run restart again instead of leaving the pods on a stale key.
applied_sha=""
if applied_sha="$(read_secret_value "$TALOS_CLOUD_NAMESPACE" crowdsec-bouncer-applied key-sha256)"; then
    :
else
    status=$?
    [ "$status" -eq 1 ] || exit "$status"
    applied_sha=""
fi
desired_sha="$(printf '%s' "$bouncer_key" | sha256sum | awk '{print $1}')"
rotated=0
if [ "$applied_sha" != "$desired_sha" ]; then
    rotated=1
fi

# kube-system: Traefik resolves a middleware's secret in the route's namespace.
"${KUBECTL[@]}" -n kube-system create secret generic traefik-dashboard-basic-auth \
    --from-literal=users="$(bcrypt_hash "${USER}" "${PASSWORD}")" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f -

# The same key in both namespaces that read it: the bouncer mounts it in
# kube-system, the LAPI registers the bouncer from the copy in talos-cloud.
"${KUBECTL[@]}" -n kube-system create secret generic crowdsec-bouncer-key \
    --from-literal="BOUNCER_KEY_traefik=${bouncer_key}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f -
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic crowdsec-keys \
    --from-literal="BOUNCER_KEY_traefik=${bouncer_key}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f -

if [ "$rotated" -eq 1 ]; then
    # CrowdSec registers a bouncer from its environment at startup, so the LAPI
    # restarts to register this key; Traefik restarts to reread the mounted file.
    # Wait for each rollout before recording the marker: a blocked rollout must
    # leave it stale so the next run retries instead of claiming success.
    if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment crowdsec-lapi >/dev/null 2>&1; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/crowdsec-lapi >/dev/null
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/crowdsec-lapi --timeout=120s >/dev/null
    fi
    if "${KUBECTL[@]}" -n kube-system get deployment traefik >/dev/null 2>&1; then
        "${KUBECTL[@]}" -n kube-system rollout restart deployment/traefik >/dev/null
        "${KUBECTL[@]}" -n kube-system rollout status deployment/traefik --timeout=120s >/dev/null
    fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic crowdsec-bouncer-applied \
        --from-literal="key-sha256=${desired_sha}" \
        --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null
    echo "Rotated the CrowdSec bouncer key and restarted the LAPI and Traefik"
fi

echo "Added the Traefik dashboard credentials (user: ${USER})"
echo "Added the CrowdSec bouncer key"
