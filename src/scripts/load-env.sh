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
PLATFORM_NAME="${PLATFORM_NAME:-kosmos}"
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME}.local}"
if [ "${KOSMOS_ENV:-local}" = "demo" ]; then
    _enenv_issuer_domain="${KOSMOS_PUBLIC_DOMAIN:-}"
else
    _enenv_issuer_domain="${PLATFORM_DOMAIN}"
fi
KOSMOS_ISSUER="${KOSMOS_ISSUER:-https://auth.${_enenv_issuer_domain}/realms/${PLATFORM_NAME}}"
KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-${PLATFORM_NAME}}"
export PLATFORM_NAME PLATFORM_DOMAIN KOSMOS_ISSUER KOSMOS_NAMESPACE
unset _enenv_dir _enenv_root _enenv_merged _enenv_line _enenv_key _enenv_issuer_domain
