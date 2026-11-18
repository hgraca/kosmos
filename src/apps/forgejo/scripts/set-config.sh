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
tokens_css="$(mktemp "${TMPDIR:-/tmp}/forgejo-tokens.XXXXXX.css")"
trap 'rm -f "$rendered" "$tokens_css"' EXIT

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

echo "Added Forgejo config"

# --- the theme -------------------------------------------------------------
# The look is the design system's, not Forgejo's: one generated stylesheet holds
# every variant exactly as the site builds it, and `theme/kosmos.css` maps
# Forgejo's palette properties onto the tokens. The template in `theme/header.tmpl`
# is the hook Forgejo provides at the end of <head>; it reads the variant and
# mode the site mirrored into the `kosmos-theme` cookie.
THEME_DIR="src/apps/forgejo/theme"

for var in "$THEME_DIR/header.tmpl" "$THEME_DIR/kosmos.css" src/design-system/build.mjs; do
    if [ ! -f "$var" ]; then
        echo "Missing Forgejo theme file: $var" >&2
        exit 1
    fi
done

if ! command -v node >/dev/null 2>&1; then
    echo "node is required to generate the Forgejo theme's design tokens" >&2
    exit 1
fi
node src/design-system/build.mjs --out "$tokens_css" >/dev/null || {
    echo "Could not generate the design tokens for the Forgejo theme" >&2
    exit 1
}

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create configmap forgejo-theme \
    --from-file=header.tmpl="$THEME_DIR/header.tmpl" \
    --from-file=kosmos-tokens.css="$tokens_css" \
    --from-file=kosmos.css="$THEME_DIR/kosmos.css" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Forgejo theme config"

# A subPath mount is not refreshed in a running pod, so a changed app.ini or a
# rebuilt theme only takes effect after a restart.
if kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get deployment forgejo >/dev/null 2>&1; then
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout restart deployment/forgejo >/dev/null
fi
