#!/usr/bin/env bash
# Points the kosmos realm at the Kosmos login theme, and restarts Keycloak when
# the theme files change.
#
# The realm import only runs for a realm that does not exist yet, so an existing
# realm keeps whatever theme it had: the pointer has to be set through the admin
# API on every apply. Keycloak also caches themes in memory, so new files are
# invisible to a running process — the pod template carries the hash of the
# ConfigMap content, and a changed hash rolls the deployment.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
THEME="kosmos"

fail() {
    echo "Keycloak login theme: $*" >&2
    exit 1
}

echo "Wiring the Kosmos themes"

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/keycloak --timeout=300s >/dev/null ||
    fail "keycloak did not become ready"

theme_hash="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get configmap keycloak-theme -o json |
    jq -S -c '.data' | sha256sum | cut -c1-16)"
[ -n "$theme_hash" ] || fail "could not hash the keycloak-theme configmap"

running_hash="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment keycloak \
    -o jsonpath='{.spec.template.metadata.annotations.kosmos-theme-hash}' 2>/dev/null || true)"

# Restart before the realm points at the theme: a running process cannot see
# files that appeared in its themes directory.
if [ "$theme_hash" != "$running_hash" ]; then
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" patch deployment keycloak --type merge -p \
        "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"kosmos-theme-hash\":\"${theme_hash}\"}}}}}" >/dev/null
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/keycloak --timeout=300s >/dev/null ||
        fail "keycloak did not restart with the new theme"
fi

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/keycloak -- \
    bash -c "test -f /opt/keycloak/themes/${THEME}/login/theme.properties" ||
    fail "the ${THEME} theme is not mounted in the pod"

# kcadm authenticates with the bootstrap admin the container already holds, and
# keeps its session under /tmp so the read-only paths stay untouched.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/keycloak -- bash -c '
    export HOME=/tmp
    /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 ||
        { echo "cannot authenticate to keycloak" >&2; exit 1; }
    /opt/keycloak/bin/kcadm.sh update realms/kosmos -s loginTheme=kosmos -s accountTheme=kosmos >/dev/null 2>&1 ||
        { echo "cannot point the kosmos realm at the kosmos themes" >&2; exit 1; }
' || fail "could not set the realm login theme"

# The realm import runs only for a realm that does not exist, so the sign-up
# client's secret and its service account's roles are reconciled on every apply.
signup_secret="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get secret signup-oauth \
    -o jsonpath='{.data.kc-client-secret}' 2>/dev/null | base64 -d 2>/dev/null || true)"
if [ -z "${signup_secret}" ]; then
    echo "Sign-up is disabled here; the signup client is left alone"
else
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/keycloak -- \
    env SIGNUP_SECRET="${signup_secret}" bash -c '
    export HOME=/tmp
    K=/opt/keycloak/bin/kcadm.sh
    $K config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 ||
        { echo "cannot authenticate to keycloak" >&2; exit 1; }
    # A realm that predates this client keeps its import: create it here, or an
    # upgrade apply fails before it can configure the one thing it is missing.
    id="$($K get clients -r kosmos -q clientId=signup --fields id --format csv --noquotes 2>/dev/null)"
    if [ -z "$id" ]; then
        $K create clients -r kosmos \
            -s clientId=signup -s name="Account sign-up" -s enabled=true \
            -s protocol=openid-connect -s publicClient=false \
            -s standardFlowEnabled=false -s implicitFlowEnabled=false \
            -s directAccessGrantsEnabled=false -s serviceAccountsEnabled=true >/dev/null 2>&1 ||
            { echo "cannot create the signup client" >&2; exit 1; }
        id="$($K get clients -r kosmos -q clientId=signup --fields id --format csv --noquotes 2>/dev/null)"
    fi
    [ -n "$id" ] || { echo "the signup client is missing from the realm" >&2; exit 1; }
    $K update "clients/$id" -r kosmos -s secret="$SIGNUP_SECRET" >/dev/null 2>&1 ||
        { echo "cannot set the signup client secret" >&2; exit 1; }
    for role in manage-users view-users query-groups; do
        $K add-roles -r kosmos --uusername service-account-signup \
            --cclientid realm-management --rolename "$role" >/dev/null 2>&1 ||
            { echo "cannot grant $role to the signup service account" >&2; exit 1; }
    done
' || fail "could not reconcile the sign-up client"
fi

echo "Kosmos themes in place"
