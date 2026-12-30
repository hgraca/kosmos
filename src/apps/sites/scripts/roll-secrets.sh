#!/usr/bin/env bash
# Rolls the Portal Deployments when the Secrets they read as env vars change.
# A running container keeps the environment it started with, so a rotated
# Secret reaches it only through a new pod.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
# A workstation reaches the cluster through the checkout's kubeconfig; the
# in-cluster Job that runs this reaches it through its ServiceAccount.
KUBECTL=(kubectl)
if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi

fail() {
    echo "Sites secrets roll: $*" >&2
    exit 1
}

deployment_present() { # <name>; 1 only for a genuine NotFound
    local err
    if err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "$1" -o name 2>&1 >/dev/null)"; then
        return 0
    fi
    case "${err}" in
        *"not found"* | *NotFound*) return 1 ;;
        *) fail "could not read deployment $1: ${err}" ;;
    esac
}

# Hashes the Secret's data map, or prints nothing when the Secret is absent.
secret_hash() { # <secret>
    local name="$1" json
    if ! json="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret "$name" \
        --ignore-not-found -o json 2>&1)"; then
        fail "could not read ${name}: ${json}"
    fi
    [ -n "$json" ] || return 0
    printf '%s' "$json" | jq -S -c '.data // {}' | sha256sum | cut -c1-16
}

roll_if_changed() { # <deployment> <annotation>=<hash>...
    local deployment="$1"
    shift
    deployment_present "$deployment" || return 0
    local json pair key hash current changed=0 fields=""
    json="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment "$deployment" -o json 2>/dev/null)" ||
        fail "could not read deployment ${deployment}"
    for pair in "$@"; do
        key="${pair%%=*}"
        hash="${pair#*=}"
        [ -n "$hash" ] || continue
        current="$(jq -r --arg key "$key" '.spec.template.metadata.annotations[$key] // ""' <<<"$json")"
        [ "$current" = "$hash" ] && continue
        changed=1
        if [ -n "$fields" ]; then fields+=","; fi
        fields+="\"${key}\":\"${hash}\""
    done
    if [ "$changed" -eq 0 ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status "deployment/${deployment}" --timeout=180s >/dev/null ||
            fail "${deployment} is not ready on the current secret"
        return 0
    fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment "$deployment" --type merge -p \
        "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{${fields}}}}}}" >/dev/null ||
        fail "could not roll ${deployment}"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status "deployment/${deployment}" --timeout=180s >/dev/null ||
        fail "${deployment} did not become ready with the new secret"
    echo "    rolled ${deployment}"
}

core_hash="$(secret_hash sites-core-db)"
mail_hash="$(secret_hash sites-mail)"

roll_if_changed sites \
    "talos-cloud-sites-core-db-hash=${core_hash}" \
    "talos-cloud-sites-mail-hash=${mail_hash}"
roll_if_changed sites-importer \
    "talos-cloud-sites-mail-hash=${mail_hash}"

echo "Sites secret hashes converged"
