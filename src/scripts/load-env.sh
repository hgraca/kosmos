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
unset _enenv_dir _enenv_root _enenv_merged _enenv_line _enenv_key
