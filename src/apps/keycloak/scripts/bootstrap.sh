#!/usr/bin/env bash
# Points the talos-cloud realm at the Talos Cloud login theme and its environment-dependent
# attributes, and restarts Keycloak when the theme files change.
#
# The realm import only runs for a realm that does not exist yet, so an existing
# realm keeps whatever theme it had: the pointer has to be set through the admin
# API on every apply. Keycloak also caches themes in memory, so new files are
# invisible to a running process — the pod template carries the hash of the
# ConfigMap content, and a changed hash rolls the deployment.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
# A workstation reaches the cluster through the checkout's kubeconfig; the
# in-cluster Job that runs this reaches it through its ServiceAccount.
KUBECTL=(kubectl)
if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi
THEME="${TALOS_CLOUD_ISSUER_REALM:-${PLATFORM_NAME:-talos-cloud}}"

fail() {
    echo "Keycloak login theme: $*" >&2
    exit 1
}

echo "Wiring the Talos Cloud themes"

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment keycloak || fail "keycloak deployment did not appear"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/keycloak --timeout=300s >/dev/null ||
    fail "keycloak did not become ready"

theme_hash="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get configmap keycloak-theme -o json |
    jq -S -c '.data' | sha256sum | cut -c1-16)"
[ -n "$theme_hash" ] || fail "could not hash the keycloak-theme configmap"

running_hash="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment keycloak \
    -o jsonpath='{.spec.template.metadata.annotations.talos-cloud-theme-hash}' 2>/dev/null || true)"

# Restart before the realm points at the theme: a running process cannot see
# files that appeared in its themes directory.
if [ "$theme_hash" != "$running_hash" ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment keycloak --type merge -p \
        "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-theme-hash\":\"${theme_hash}\"}}}}}" >/dev/null
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/keycloak --timeout=300s >/dev/null ||
        fail "keycloak did not restart with the new theme"
fi

if ! probe_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/keycloak -- \
    bash -c "test -f /opt/keycloak/themes/${THEME}/login/theme.properties" 2>&1)"; then
    fail "the ${THEME} theme is not mounted in the pod: ${probe_err}"
fi

# kcadm authenticates with the bootstrap admin the container already holds, and
# keeps its session under /tmp so the read-only paths stay untouched.
#
# The realm attributes come from the same helper the template render uses: the
# import only runs for a realm that does not exist yet, so an existing realm
# keeps whatever it had and a fresh one must not disagree with it.
# shellcheck source=src/apps/keycloak/scripts/realm-attributes.sh
. src/apps/keycloak/scripts/realm-attributes.sh

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/keycloak -- env THEME="$THEME" bash -c '
    export HOME=/tmp
    K=/opt/keycloak/bin/kcadm.sh
    "$K" config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 ||
        { echo "cannot authenticate to keycloak" >&2; exit 1; }
    "$K" update "realms/$THEME" \
        -s displayName=Talos \
        -s loginTheme=$THEME -s accountTheme=$THEME \
        -s bruteForceProtected="$1" \
        -s resetPasswordAllowed="$2" \
        -s passwordPolicy="$3" \
        -s eventsEnabled=true -s adminEventsEnabled=true \
        -s eventsExpiration=7776000 >/dev/null 2>&1 ||
        { echo "cannot set the $THEME realm attributes" >&2; exit 1; }
    # Written even when there is no transport: an empty object clears the one a
    # realm already had, or a moved environment keeps sending to a dead host.
    # Where Inbuxa runs the seeder owns smtpServer (its app password is dynamic),
    # so this apply must not reset it.
    if [ "$5" = yes ]; then
        "$K" update "realms/$THEME" -s smtpServer="$4" >/dev/null 2>&1 ||
            { echo "cannot set the $THEME realm mail transport" >&2; exit 1; }
    fi
    # The seeder stores its request-specific signup proof on the realm user;
    # only the administrative context may read or write that attribute.
    "$K" update users/profile -r "$THEME" -s unmanagedAttributePolicy=ADMIN_EDIT >/dev/null 2>&1 ||
        { echo "cannot set the unmanaged attribute policy" >&2; exit 1; }
' bash "$REALM_BRUTE_FORCE" "$REALM_RESET_PASSWORD" "$REALM_PASSWORD_POLICY" "$REALM_SMTP_JSON" "$REALM_SMTP_UPDATE" ||
    fail "could not set the realm attributes"

# Only the session service may use the password grant: the flow below stops
# running the OTP step, so any other client with the grant would let a password
# alone sign in for a member who enrolled a second factor.
grant_clients="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/keycloak -- env THEME="$THEME" bash -c '
    export HOME=/tmp
    K=/opt/keycloak/bin/kcadm.sh
    "$K" config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 ||
        { echo "cannot authenticate to keycloak" >&2; exit 1; }
    "$K" get clients -r "$THEME"
')" || fail "could not read the realm clients"

while IFS=$'\t' read -r client_uuid client_id; do
    [ -n "${client_uuid}" ] || continue
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/keycloak -- env THEME="$THEME" bash -c '
        export HOME=/tmp
        K=/opt/keycloak/bin/kcadm.sh
        "$K" config credentials --server http://localhost:8080 --realm master \
            --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 || exit 1
        "$K" update "clients/$1" -r "$THEME" -s directAccessGrantsEnabled=false >/dev/null
    ' bash "${client_uuid}" || fail "could not remove the direct grant from ${client_id}"
    echo "    disabled direct access grants on the ${client_id} client"
done < <(jq -r '.[] | select(.directAccessGrantsEnabled == true and .clientId != "sites-sessions") | "\(.id)\t\(.clientId)"' <<<"$grant_clients")

# The portal proves a member's current password with a password grant through
# `sites-sessions`. The default direct grant flow carries a conditional OTP step
# that refuses a correct password for every member with TOTP, which no API client
# can satisfy; the grant is for verifying the password, not signing in.
grant_executions="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/keycloak -- env THEME="$THEME" bash -c '
    export HOME=/tmp
    K=/opt/keycloak/bin/kcadm.sh
    "$K" config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 ||
        { echo "cannot authenticate to keycloak" >&2; exit 1; }
    "$K" get "authentication/flows/direct%20grant/executions" -r "$THEME"
')" || fail "could not read the direct grant flow"

otp_flow="$(jq -c '[.[] | select(.authenticationFlow == true and .requirement == "CONDITIONAL") | .requirement = "DISABLED"][0] // empty' <<<"$grant_executions")"
if [ -n "$otp_flow" ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i deployment/keycloak -- env THEME="$THEME" bash -c '
        export HOME=/tmp
        K=/opt/keycloak/bin/kcadm.sh
        "$K" config credentials --server http://localhost:8080 --realm master \
            --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 || exit 1
        "$K" update "authentication/flows/direct%20grant/executions" -r "$THEME" -n -f -
    ' <<<"$otp_flow" >/dev/null || fail "could not disable the direct-grant OTP step"
    echo "    disabled the direct-grant OTP step"
fi


echo "Talos Cloud themes in place"
