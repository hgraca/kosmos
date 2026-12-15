#!/usr/bin/env bash
# The key that seals a sign-up request on its way to the seeder. It lives in a
# Secret so both pods carry the same one, and it survives an apply.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KOSMOS_ENV="${KOSMOS_ENV:-local}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
COMMON="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
BASE="${KOSMOS_PROJECT_ROOT:-${COMMON:+$(dirname "$COMMON")}}"
mkdir -p "${BASE:-$ROOT}/storage/sites-sessions"

# Sign-up exists only where it is allowed: development, unless a deployment says
# otherwise. Without the key the portal answers 404.
signup_enabled="${SIGNUP_ENABLED:-}"
if [ -z "${signup_enabled}" ]; then
    if [ "${KOSMOS_ENV}" = "local" ]; then signup_enabled=true; else signup_enabled=false; fi
fi

if [ "${signup_enabled}" != "true" ]; then
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete secret signup-key --ignore-not-found=true >/dev/null
    echo "Sign-up is disabled in ${KOSMOS_ENV}"
    exit 0
fi

key="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get secret signup-key \
    -o jsonpath='{.data.key}' 2>/dev/null | base64 -d 2>/dev/null || true)"
[ -n "$key" ] || key="$(openssl rand -base64 32 | tr -d '\n')"

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" create secret generic signup-key \
    --from-literal=key="$key" \
    --dry-run=client -o yaml | "${KUBECTL[@]}" apply -f - >/dev/null

echo "Added the sign-up key"
