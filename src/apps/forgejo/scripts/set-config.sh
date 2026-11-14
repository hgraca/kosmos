#!/usr/bin/env bash
# Renders app.ini from the committed template. The template is committed; the
# rendered file carries the database password and the instance secrets.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
TEMPLATE="src/apps/forgejo/config/app.ini.template"

for var in FORGEJO_POSTGRESQL_DATABASE FORGEJO_POSTGRESQL_USERNAME FORGEJO_POSTGRESQL_PASSWORD \
    FORGEJO_SECRET_KEY FORGEJO_INTERNAL_TOKEN FORGEJO_JWT_SECRET FORGEJO_LFS_JWT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# Forgejo decodes this as URL-safe base64; '+', '/' and '=' fail at runtime.
for var in FORGEJO_JWT_SECRET FORGEJO_LFS_JWT_SECRET; do
    case "${!var}" in
        *[!A-Za-z0-9_-]*)
            echo "${var} must be URL-safe base64 (no '+', '/' or '=')" >&2
            exit 1
            ;;
    esac
done

if [ ! -f "$TEMPLATE" ]; then
    echo "Missing config template: $TEMPLATE" >&2
    exit 1
fi

escape_sed() {
    printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'
}

rendered="$(mktemp "${TMPDIR:-/tmp}/forgejo-app-ini.XXXXXX")"
trap 'rm -f "$rendered"' EXIT

sed \
    -e "s|__DB_NAME__|$(escape_sed "$FORGEJO_POSTGRESQL_DATABASE")|g" \
    -e "s|__DB_USER__|$(escape_sed "$FORGEJO_POSTGRESQL_USERNAME")|g" \
    -e "s|__DB_PASSWORD__|$(escape_sed "$FORGEJO_POSTGRESQL_PASSWORD")|g" \
    -e "s|__SECRET_KEY__|$(escape_sed "$FORGEJO_SECRET_KEY")|g" \
    -e "s|__INTERNAL_TOKEN__|$(escape_sed "$FORGEJO_INTERNAL_TOKEN")|g" \
    -e "s|__JWT_SECRET__|$(escape_sed "$FORGEJO_JWT_SECRET")|g" \
    -e "s|__LFS_JWT_SECRET__|$(escape_sed "$FORGEJO_LFS_JWT_SECRET")|g" \
    "$TEMPLATE" > "$rendered"

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create configmap forgejo-config --from-file=app.ini="$rendered" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

# A subPath mount is not refreshed in a running pod, so a changed app.ini only
# takes effect after a restart.
if kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get deployment forgejo >/dev/null 2>&1; then
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout restart deployment/forgejo >/dev/null
fi

echo "Added Forgejo config"
