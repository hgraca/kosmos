#!/usr/bin/env bash
# Converges the instance: the OIDC provider, the theme, and the defaults a new
# account starts from.
#
# Everything here is idempotent and runs on every apply — the realm import is the
# only thing in this platform that runs once, and this is the counterweight to it.
# `occ` runs as www-data because Nextcloud writes with that uid: running it as
# root leaves config and data files the web server cannot touch afterwards.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
ISSUER="${KOSMOS_ISSUER:?KOSMOS_ISSUER must be set (see .env.dist)}"
DISCOVERY="${ISSUER%/}/.well-known/openid-configuration"
CLIENT_ID="${NEXTCLOUD_OIDC_CLIENT_ID:-nextcloud}"
CLIENT_SECRET="${NEXTCLOUD_OIDC_CLIENT_SECRET:?NEXTCLOUD_OIDC_CLIENT_SECRET must be set (see .env.dist)}"
THEME_APP="kosmos_theme"
BRAND="src/design-system/assets/brand"

fail() {
    echo "Nextcloud seed: $*" >&2
    exit 1
}

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/nextcloud --timeout=600s >/dev/null ||
    fail "nextcloud did not become ready"

# Config files are mounted, and a mount reaches a running pod minutes late — long
# after this script would have used them. The deployment carries the hash of the
# config it started with, and a changed hash rolls it, the way the keycloak app
# rolls on its theme.
config_hash="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get configmap nextcloud-config -o json |
    jq -S -c '.data' | sha256sum | cut -c1-16)"
running_hash="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment nextcloud \
    -o jsonpath='{.spec.template.metadata.annotations.kosmos-config-hash}' 2>/dev/null || true)"
if [ "$config_hash" != "$running_hash" ]; then
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" patch deployment nextcloud --type merge -p \
        "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"kosmos-config-hash\":\"${config_hash}\"}}}}}" >/dev/null
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/nextcloud --timeout=600s >/dev/null ||
        fail "nextcloud did not restart with its new configuration"
fi

occ() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -- \
        runuser -u www-data -- php /var/www/html/occ "$@"
}

# Returns 0 when the app is enabled, so a re-apply does not print an error for
# the state it wants anyway.
app_enabled() {
    occ app:list --output=json 2>/dev/null | jq -e --arg a "$1" '.enabled | has($a)' >/dev/null 2>&1
}

echo "==> Enabling the OIDC backend, the groupware and the theme"
for app in user_oidc calendar contacts "$THEME_APP"; do
    if app_enabled "$app"; then
        echo "    current ${app}"
    else
        occ app:enable "$app" >/dev/null || fail "could not enable ${app}"
        echo "    enabled ${app}"
    fi
done

echo "==> Pointing the sign-in at the platform's identity"
# `--mapping-uid=preferred_username` is deliberate: the realm's username is the
# address Kosmos issued, and it is the login everywhere in the platform. The
# alternative — a claim carrying the local part — would be absent for exactly the
# people who sign up, which is the flow this must not break.
occ user_oidc:provider kosmos \
    --clientid="$CLIENT_ID" \
    --clientsecret="$CLIENT_SECRET" \
    --discoveryuri="$DISCOVERY" \
    --mapping-uid=preferred_username \
    --mapping-display-name=name \
    --mapping-email=email \
    --mapping-groups=groups \
    --group-provisioning=1 \
    --unique-uid=0 >/dev/null || fail "could not configure the OIDC provider"

# With a single provider the login form is skipped entirely; the local password
# form stays reachable only through ?direct=1, which is the break-glass path if
# the provider is unreachable.
occ config:app:set user_oidc allow_multiple_user_backends --type=string --value=0 >/dev/null ||
    fail "could not make the provider the only door"

echo "==> Dressing the instance"
occ theming:config name "Kosmos" >/dev/null || fail "could not set the instance name"
occ theming:config url "https://kosmos.local" >/dev/null || fail "could not set the instance URL"
occ theming:config slogan "more than a cloud" >/dev/null || fail "could not set the slogan"
# The palette is the token sheet's job; the theming app would only compete with
# it, so the user-facing picker that writes those colours is switched off.
occ theming:config disable-user-theming yes >/dev/null || fail "could not pin the theme"

# The theming app reads the image from the server's own filesystem, so the asset
# is streamed into the pod and applied from there.
for asset in logo:lockup/kosmos-logo.svg favicon:icon/favicon.svg; do
    key="${asset%%:*}"
    path="${asset#*:}"
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -- \
        sh -c "cat > /tmp/kosmos-${key}" < "${BRAND}/${path}" ||
        fail "could not copy the ${key}"
    occ theming:config "$key" "/tmp/kosmos-${key}" >/dev/null || fail "could not set the ${key}"
done

echo "==> Setting what a new account starts from"
# 10 GiB: the member-storage work caps a *bucket*, which is another surface.
occ config:app:set files default_quota --value="10 GB" >/dev/null ||
    fail "could not set the default quota"

echo "Nextcloud is wired to ${ISSUER}"
