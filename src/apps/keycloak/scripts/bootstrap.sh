#!/usr/bin/env bash
# Points the kosmos realm at the Kosmos login theme and its environment-dependent
# attributes, and restarts Keycloak when the theme files change.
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

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$KOSMOS_NAMESPACE" deployment keycloak || fail "keycloak deployment did not appear"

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
#
# The realm attributes come from the same helper the template render uses: the
# import only runs for a realm that does not exist yet, so an existing realm
# keeps whatever it had and a fresh one must not disagree with it.
# shellcheck source=src/apps/keycloak/scripts/realm-attributes.sh
. src/apps/keycloak/scripts/realm-attributes.sh

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/keycloak -- bash -c '
    export HOME=/tmp
    K=/opt/keycloak/bin/kcadm.sh
    "$K" config credentials --server http://localhost:8080 --realm master \
        --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null 2>&1 ||
        { echo "cannot authenticate to keycloak" >&2; exit 1; }
    "$K" update realms/kosmos \
        -s loginTheme=kosmos -s accountTheme=kosmos \
        -s bruteForceProtected="$1" \
        -s resetPasswordAllowed="$2" \
        -s passwordPolicy="$3" >/dev/null 2>&1 ||
        { echo "cannot set the kosmos realm attributes" >&2; exit 1; }
    # Written even when there is no transport: an empty object clears the one a
    # realm already had, or a moved environment keeps sending to a dead host.
    "$K" update realms/kosmos -s smtpServer="$4" >/dev/null 2>&1 ||
        { echo "cannot set the kosmos realm mail transport" >&2; exit 1; }
' bash "$REALM_BRUTE_FORCE" "$REALM_RESET_PASSWORD" "$REALM_PASSWORD_POLICY" "$REALM_SMTP_JSON" ||
    fail "could not set the realm attributes"


echo "Kosmos themes in place"
