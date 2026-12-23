#!/usr/bin/env bash
# Renders Janus's configuration with the TURN REST API key from talk-credentials
# and stores it as a Secret, mounted over the vendor's /etc/janus/janus.jcfg.
# A changed Secret reaches the running pod only through a new one.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    echo "Talk config: $*" >&2
    exit 1
}

internal_raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret talk-credentials \
    --ignore-not-found -o jsonpath='{.data.internal-secret}')" ||
    fail "could not read talk-credentials"
[ -n "$internal_raw" ] ||
    fail "talk-credentials is missing; apply the talk app's secrets first"
internal_secret="$(printf '%s' "$internal_raw" | base64 -d)"

rendered="$(mktemp "${TMPDIR:-/tmp}/talk-janus-config.XXXXXX")"
trap 'rm -f "$rendered"' EXIT
INTERNAL_SECRET="$internal_secret" envsubst '${INTERNAL_SECRET}' \
    < src/apps/talk/config/janus.jcfg >"$rendered" ||
    fail "could not render the Janus configuration"

previous_raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret talk-janus-config \
    --ignore-not-found -o go-template='{{index .data "janus.jcfg"}}')" ||
    fail "could not read talk-janus-config"
previous=""
if [ -n "$previous_raw" ]; then
    previous="$(printf '%s' "$previous_raw" | base64 -d)"
fi

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" create secret generic talk-janus-config \
    --from-file=janus.jcfg="$rendered" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

changed=0
[ "$(cat "$rendered")" = "$previous" ] || changed=1

# The config is a subPath mount, which never refreshes inside a running pod.
if [ "$changed" -eq 1 ] &&
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment talk >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/talk >/dev/null
fi

echo "Added the Talk Janus configuration"
