#!/usr/bin/env bash
# Puts a client the realm template declares into the live realm.
#
# The import runs once, for a realm that does not exist yet, so a client added to
# the template afterwards never reaches a realm that is already there. The two
# alternatives were deleting the realm — and every account in it — or clicking the
# client together in the console, which no test can read back. This creates or
# updates the client from the rendered realm instead, so the template stays the
# single source and a re-apply converges.
#
# Usage: provision-client.sh <clientId>
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
THEME="${TALOS_CLOUD_ISSUER_REALM:-${PLATFORM_NAME:-talos-cloud}}"
# A workstation reaches the cluster through the checkout's kubeconfig; the
# in-cluster Job that runs this reaches it through its ServiceAccount.
KUBECTL=(kubectl)
if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi
CLIENT_ID="${1:-}"

fail() {
    echo "Keycloak client provisioning: $*" >&2
    exit 1
}

[ -n "$CLIENT_ID" ] || fail "a client id is required"
[[ "$CLIENT_ID" =~ ^[A-Za-z0-9._-]+$ ]] || fail "invalid client id: ${CLIENT_ID}"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/keycloak --timeout=300s >/dev/null ||
    fail "keycloak did not become ready"

# The rendered realm is what was imported, so it is what the client is taken
# from: one description, no second one to drift.
rendered="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get configmap keycloak-realm -o json |
    jq -r '.data | to_entries[] | select(.key | endswith(".json")) | .value')" ||
    fail "cannot read the keycloak-realm configmap"
[ -n "$rendered" ] || fail "the keycloak-realm configmap holds no rendered realm"

client_json="$(jq -c --arg id "$CLIENT_ID" '.clients[] | select(.clientId == $id)' <<<"$rendered")"
[ -n "$client_json" ] || fail "the realm template declares no client ${CLIENT_ID}"

# kcadm keeps its session under /tmp, and the credentials come from the bootstrap
# admin the container already holds.
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i deployment/keycloak -- \
    env CLIENT_JSON="$client_json" CLIENT_ID="$CLIENT_ID" REALM="$THEME" bash -c '
        set -euo pipefail
        export HOME=/tmp
        K=/opt/keycloak/bin/kcadm.sh
        "$K" config credentials --server http://localhost:8080 --realm master \
            --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 ||
            { echo "cannot authenticate to keycloak" >&2; exit 1; }
        id="$("$K" get clients -r "$REALM" -q clientId="$CLIENT_ID" --fields id --format csv --noquotes 2>/dev/null | tr -d "\r" | tail -n1)"
        if [ -n "$id" ]; then
            printf "%s" "$CLIENT_JSON" | "$K" update "clients/$id" -r "$REALM" -f - >/dev/null ||
                { echo "cannot update client $CLIENT_ID" >&2; exit 1; }
            echo "client ${CLIENT_ID} is current"
        else
            printf "%s" "$CLIENT_JSON" | "$K" create clients -r "$REALM" -f - >/dev/null ||
                { echo "cannot create client $CLIENT_ID" >&2; exit 1; }
            echo "client ${CLIENT_ID} created"
        fi
    '

echo "Keycloak client ${CLIENT_ID} is in place"
