#!/usr/bin/env bash
# Renders the committed realm template into the JSON that is actually imported.
#
# The template holds no secret and no environment-specific setting: the secrets
# and the realm attributes are injected here, so a committed file can never point
# a deployment at a transport it does not have.
#
# Usage: render-realm.sh <output.json>
set -euo pipefail

TEMPLATE="src/apps/keycloak/config/realm.json"
OUT="${1:-}"
# The realm name and the platform's local domain are the template's two
# placeholders; both come from the one PLATFORM_NAME declaration.
REALM="${TALOS_CLOUD_ISSUER_REALM:-${PLATFORM_NAME:-talos-cloud}}"
DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

if [ -z "$OUT" ]; then
    echo "render-realm.sh needs the output path" >&2
    exit 1
fi

required=(
    KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_EMAIL
    KEYCLOAK_REALM_ADMIN_USERNAME KEYCLOAK_REALM_ADMIN_EMAIL
    KEYCLOAK_USER_USERNAME KEYCLOAK_USER_EMAIL
    KEYCLOAK_USER2_USERNAME KEYCLOAK_USER2_EMAIL
    FORGEJO_OIDC_CLIENT_SECRET OAUTH2_PROXY_CLIENT_SECRET NEXTCLOUD_OIDC_CLIENT_SECRET ARGOCD_OIDC_CLIENT_SECRET
)
gated=(
    FORGEJO_OIDC_CLIENT_SECRET OAUTH2_PROXY_CLIENT_SECRET NEXTCLOUD_OIDC_CLIENT_SECRET ARGOCD_OIDC_CLIENT_SECRET
)
# Local and the demo seed every password as the username, so their .env
# passwords are never injected and must not be required or gated.
case "${TALOS_CLOUD_ENV:-local}" in
local | demo) ;;
*)
    required+=(
        KEYCLOAK_ADMIN_PASSWORD KEYCLOAK_REALM_ADMIN_PASSWORD
        KEYCLOAK_USER_PASSWORD KEYCLOAK_USER2_PASSWORD
    )
    gated+=(
        KEYCLOAK_ADMIN_PASSWORD KEYCLOAK_REALM_ADMIN_PASSWORD
        KEYCLOAK_USER_PASSWORD KEYCLOAK_USER2_PASSWORD
    )
    ;;
esac

for var in "${required[@]}"; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# The realm this renders carries the clients' secrets and the portal accounts,
# so a placeholder must not reach the ConfigMap outside local.
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
for secret in "${gated[@]}"; do
    refuse_template_secret "$secret" || exit 1
done

if [ ! -f "$TEMPLATE" ]; then
    echo "Missing realm template: $TEMPLATE" >&2
    exit 1
fi

# shellcheck source=src/apps/keycloak/scripts/realm-attributes.sh
. src/apps/keycloak/scripts/realm-attributes.sh

# Development and the ephemeral demo run on guessable credentials: every
# declared user's password is its own username, so nothing in the environment
# has to be looked up. Any other environment takes the secrets from .env.
case "${TALOS_CLOUD_ENV:-local}" in
local | demo)
    realm_admin_password="$KEYCLOAK_REALM_ADMIN_USERNAME"
    user_password="$KEYCLOAK_USER_USERNAME"
    user2_password="$KEYCLOAK_USER2_USERNAME"
    ;;
*)
    realm_admin_password="$KEYCLOAK_REALM_ADMIN_PASSWORD"
    user_password="$KEYCLOAK_USER_PASSWORD"
    user2_password="$KEYCLOAK_USER2_PASSWORD"
    ;;
esac

jq \
    --arg realm "$REALM" \
    --arg domain "$DOMAIN" \
    --arg admin_username "${KEYCLOAK_REALM_ADMIN_USERNAME:-$KEYCLOAK_ADMIN_USERNAME}" \
    --arg admin_password "$realm_admin_password" \
    --arg admin_email "$KEYCLOAK_REALM_ADMIN_EMAIL" \
    --arg user_username "$KEYCLOAK_USER_USERNAME" \
    --arg user_password "$user_password" \
    --arg user_email "$KEYCLOAK_USER_EMAIL" \
    --arg user2_username "$KEYCLOAK_USER2_USERNAME" \
    --arg user2_password "$user2_password" \
    --arg user2_email "$KEYCLOAK_USER2_EMAIL" \
    --arg forgejo_secret "$FORGEJO_OIDC_CLIENT_SECRET" \
    --arg oauth2_secret "$OAUTH2_PROXY_CLIENT_SECRET" \
    --arg nextcloud_secret "$NEXTCLOUD_OIDC_CLIENT_SECRET" \
    --arg argocd_secret "$ARGOCD_OIDC_CLIENT_SECRET" \
    --argjson brute "$REALM_BRUTE_FORCE" \
    --argjson reset "$REALM_RESET_PASSWORD" \
    --arg policy "$REALM_PASSWORD_POLICY" \
    --arg smtp "$REALM_SMTP_JSON" \
    'walk(if type == "string" then gsub("__REALM__"; $realm) | gsub("__DOMAIN__"; $domain) else . end)
     | .users[0].username = $admin_username
     | .users[0].credentials[0].value = $admin_password
     | .users[0].email = $admin_email
     | .users[1].username = $user_username
     | .users[1].credentials[0].value = $user_password
     | .users[1].email = $user_email
     | .users[2].username = $user2_username
     | .users[2].credentials[0].value = $user2_password
     | .users[2].email = $user2_email
     | (.clients[] | select(.clientId == "forgejo") | .secret) = $forgejo_secret
     | (.clients[] | select(.clientId == "oauth2-proxy") | .secret) = $oauth2_secret
     | (.clients[] | select(.clientId == "nextcloud") | .secret) = $nextcloud_secret
     | (.clients[] | select(.clientId == "argocd") | .secret) = $argocd_secret
     | .bruteForceProtected = $brute
     | .resetPasswordAllowed = $reset
     | (if $policy == "" then del(.passwordPolicy) else .passwordPolicy = $policy end)
     | (if $smtp == "{}" then .smtpServer = {} else .smtpServer = ($smtp | fromjson) end)
    ' "$TEMPLATE" > "$OUT" || {
    echo "Could not render ${TEMPLATE} with jq" >&2
    exit 1
}
