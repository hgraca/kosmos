#!/usr/bin/env bash
# Generates and keeps the three shared secrets the Talk backend and coturn use.
#
# Regenerating one on every apply would leave the backend, coturn and the drive
# disagreeing until all three restart. Rotation therefore spans the platform:
# this script writes the new Secret and restarts both deployments; the drive's
# seed takes the new signaling and TURN secrets on its own pass.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Talk secrets: $*" >&2
    exit 1
}

# Returns 0 with the stored value of one key, or 1 when it is not there. An API
# error is neither: generating a new secret over one would diverge the services.
stored() {
    local raw
    raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret talk-credentials \
        --ignore-not-found -o jsonpath="{.data.$1}")" || {
        echo "ERROR: could not read talk-credentials" >&2
        return 2
    }
    [ -n "$raw" ] || return 1
    printf '%s' "$raw" | base64 -d
}

previous() { # <key>
    local value
    if value="$(stored "$1")"; then
        printf '%s' "$value"
    else
        local status=$?
        [ "$status" -eq 1 ] || exit "$status"
        printf ''
    fi
}

choose() { # <override> <previous>
    local value="$1" previous_value="$2"
    case "$value" in
        "" | CHANGE_ME_*)
            # The template's value is not a secret. Take the one an earlier
            # apply generated, so the services keep agreeing across applies.
            value="$previous_value"
            ;;
    esac
    [ -n "$value" ] || value="$(openssl rand -hex 32)"
    printf '%s' "$value"
}

signaling_previous="$(previous signaling-secret)"
turn_previous="$(previous turn-secret)"
internal_previous="$(previous internal-secret)"

signaling_secret="$(choose "${TALK_SIGNALING_SECRET:-}" "$signaling_previous")"
turn_secret="$(choose "${TALK_TURN_SECRET:-}" "$turn_previous")"
internal_secret="$(choose "${TALK_INTERNAL_SECRET:-}" "$internal_previous")"

for pair in "signaling-secret:${signaling_secret}" "turn-secret:${turn_secret}" "internal-secret:${internal_secret}"; do
    name="${pair%%:*}"
    value="${pair#*:}"
    if [ "${#value}" -lt 32 ]; then
        fail "${name} must be at least 32 characters"
    fi
done

changed=0
[ "$signaling_secret" = "$signaling_previous" ] || changed=1
[ "$turn_secret" = "$turn_previous" ] || changed=1
[ "$internal_secret" = "$internal_previous" ] || changed=1

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic talk-credentials \
    --from-literal=signaling-secret="${signaling_secret}" \
    --from-literal=turn-secret="${turn_secret}" \
    --from-literal=internal-secret="${internal_secret}" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

# Changed Secrets reach the containers only through new pods: they are
# environment variables fixed at container start.
if [ "$changed" -eq 1 ]; then
    for deployment in talk talk-turn; do
        if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "$deployment" >/dev/null 2>&1; then
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/"$deployment" >/dev/null
        fi
    done
fi

echo "Added the Talk secrets"
