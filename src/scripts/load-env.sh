#!/usr/bin/env bash
# Source: layer .env.dist then .env, caller wins.
# Usage: . load-env.sh [checkout-root]
_enenv_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_enenv_root="${1:-.}"
if ! _enenv_merged="$(bash "${_enenv_dir}/merge-env.sh" \
    "${_enenv_root}/.env.dist" "${_enenv_root}/.env")"; then
    return 1 2>/dev/null || exit 1
fi
while IFS= read -r _enenv_line; do
    [ -n "${_enenv_line}" ] || continue
    _enenv_key="${_enenv_line%%=*}"
    [ -n "${_enenv_key}" ] || continue
    [ -z "${!_enenv_key+x}" ] || continue
    export "${_enenv_key}=${_enenv_line#*=}"
done <<<"${_enenv_merged}"
# Derived from PLATFORM_NAME when the files do not set them, so a script run
# without make still knows the domain, issuer and namespace.
PLATFORM_NAME="${PLATFORM_NAME:-talos-cloud}"
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME}.local}"
if [ "${TALOS_CLOUD_ENV:-local}" = "demo" ]; then
    _enenv_issuer_domain="${TALOS_CLOUD_PUBLIC_DOMAIN:-}"
else
    _enenv_issuer_domain="${PLATFORM_DOMAIN}"
fi
TALOS_CLOUD_ISSUER="${TALOS_CLOUD_ISSUER:-https://auth.${_enenv_issuer_domain}/realms/${PLATFORM_NAME}}"
TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME}}"
KEYCLOAK_REALM_ADMIN_USERNAME="${KEYCLOAK_REALM_ADMIN_USERNAME:-${PLATFORM_NAME}-admin@${PLATFORM_DOMAIN}}"
KEYCLOAK_USER_USERNAME="${KEYCLOAK_USER_USERNAME:-user1@${PLATFORM_DOMAIN}}"
KEYCLOAK_USER2_USERNAME="${KEYCLOAK_USER2_USERNAME:-user2@${PLATFORM_DOMAIN}}"
export PLATFORM_NAME PLATFORM_DOMAIN TALOS_CLOUD_ISSUER TALOS_CLOUD_NAMESPACE \
    KEYCLOAK_REALM_ADMIN_USERNAME KEYCLOAK_USER_USERNAME KEYCLOAK_USER2_USERNAME
unset _enenv_dir _enenv_root _enenv_merged _enenv_line _enenv_key _enenv_issuer_domain
