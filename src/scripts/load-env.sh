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
# Derived from PLATFORM_NAME and the environment when the files do not set
# them, so a script run without make still knows the domain, issuer and
# namespace.
PLATFORM_NAME="${PLATFORM_NAME:-talos-cloud}"
TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"
if [ -z "${PLATFORM_DOMAIN:-}" ]; then
    if _enenv_domain_out="$(bash "${_enenv_dir}/env-domain.sh" "${TALOS_CLOUD_ENV}" "${PLATFORM_NAME}")"; then
        PLATFORM_DOMAIN="${_enenv_domain_out}"
    elif [ "${TALOS_CLOUD_ENV}" = "local" ]; then
        PLATFORM_DOMAIN="${PLATFORM_NAME}.local"
    else
        echo "ERROR: no domain for TALOS_CLOUD_ENV=${TALOS_CLOUD_ENV} (see src/scripts/env-domain.sh)" >&2
        return 1 2>/dev/null || exit 1
    fi
fi
# Outside local the domain is the environment's own, never a stale .env value;
# the Makefile refuses the same mismatch. A failed lookup is an error here, not
# a skipped check: a script must never publish a domain it could not derive.
if [ "${TALOS_CLOUD_ENV}" != "local" ]; then
    if ! _enenv_env_domain="$(bash "${_enenv_dir}/env-domain.sh" "${TALOS_CLOUD_ENV}" "${PLATFORM_NAME}")"; then
        echo "ERROR: no domain for TALOS_CLOUD_ENV=${TALOS_CLOUD_ENV} (see src/scripts/env-domain.sh)" >&2
        return 1 2>/dev/null || exit 1
    fi
    if [ "${PLATFORM_DOMAIN}" != "${_enenv_env_domain}" ]; then
        echo "ERROR: PLATFORM_DOMAIN must be ${_enenv_env_domain} for TALOS_CLOUD_ENV=${TALOS_CLOUD_ENV}: ${PLATFORM_DOMAIN}" >&2
        return 1 2>/dev/null || exit 1
    fi
fi
# The public domain is the environment's domain: a retired
# TALOS_CLOUD_PUBLIC_DOMAIN in .env is ignored, as the Makefile ignores it.
TALOS_CLOUD_PUBLIC_DOMAIN="${PLATFORM_DOMAIN}"
TALOS_CLOUD_ISSUER="${TALOS_CLOUD_ISSUER:-https://auth.${PLATFORM_DOMAIN}/realms/${PLATFORM_NAME}}"
TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME}}"
KEYCLOAK_REALM_ADMIN_USERNAME="${KEYCLOAK_REALM_ADMIN_USERNAME:-${PLATFORM_NAME}-admin@${PLATFORM_DOMAIN}}"
KEYCLOAK_USER_USERNAME="${KEYCLOAK_USER_USERNAME:-user1@${PLATFORM_DOMAIN}}"
KEYCLOAK_USER2_USERNAME="${KEYCLOAK_USER2_USERNAME:-user2@${PLATFORM_DOMAIN}}"
export PLATFORM_NAME PLATFORM_DOMAIN TALOS_CLOUD_PUBLIC_DOMAIN TALOS_CLOUD_ISSUER TALOS_CLOUD_NAMESPACE \
    KEYCLOAK_REALM_ADMIN_USERNAME KEYCLOAK_USER_USERNAME KEYCLOAK_USER2_USERNAME
unset _enenv_dir _enenv_root _enenv_merged _enenv_line _enenv_key _enenv_env_domain _enenv_domain_out
