#!/usr/bin/env bash
# Generates and keeps the JWT the Whiteboard app and the collaboration server
# both sign with.
#
# Regenerating it on every apply would leave the app and the server disagreeing
# until both restart, and the failure looks like a refused websocket. Rotation
# therefore spans both apps: this script writes the new Secret and restarts the
# collaboration server; the drive's seed takes the new value on its own pass.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Whiteboard secrets: $*" >&2
    exit 1
}

# Returns 0 with the stored value of one key, or 1 when it is not there. An API
# error is neither: generating a new secret over one would diverge the two sides.
stored() {
    local raw
    raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret whiteboard-credentials \
        --ignore-not-found -o jsonpath="{.data.$1}")" || {
        echo "ERROR: could not read whiteboard-credentials" >&2
        return 2
    }
    [ -n "$raw" ] || return 1
    printf '%s' "$raw" | base64 -d
}

previous_jwt=""
if value="$(stored jwt-secret)"; then
    previous_jwt="$value"
else
    status=$?
    [ "$status" -eq 1 ] || exit "$status"
    previous_jwt=""
fi

jwt_secret="${WHITEBOARD_JWT_SECRET:-}"
case "$jwt_secret" in
    "" | CHANGE_ME_*)
        # The template's value is not a secret. Take the one an earlier apply
        # generated, so the two sides keep agreeing across applies.
        jwt_secret="$previous_jwt"
        ;;
esac
[ -n "$jwt_secret" ] || jwt_secret="$(openssl rand -hex 32)"

if [ "${#jwt_secret}" -lt 32 ]; then
    fail "the JWT secret must be at least 32 characters"
fi

changed=0
[ "$jwt_secret" = "$previous_jwt" ] || changed=1

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic whiteboard-credentials \
    --from-literal=jwt-secret="${jwt_secret}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

# A changed Secret reaches the container only through a new pod: it is an
# environment variable fixed at container start.
if [ "$changed" -eq 1 ] &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment whiteboard >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/whiteboard >/dev/null
fi

echo "Added the Whiteboard JWT secret"
