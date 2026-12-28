#!/usr/bin/env bash
# Applies the rendered app.ini and the design-system theme as ConfigMaps. The
# template is committed; the rendered file carries the secrets and the mail
# transport the environment can actually reach.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

rendered="$(mktemp "${TMPDIR:-/tmp}/forgejo-app-ini.XXXXXX")"
tokens_css="$(mktemp "${TMPDIR:-/tmp}/forgejo-tokens.XXXXXX.css")"
trap 'rm -f "$rendered" "$tokens_css"' EXIT

src/apps/forgejo/scripts/render-config.sh "$rendered"

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create configmap forgejo-config --from-file=app.ini="$rendered" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Forgejo config"

# --- the theme -------------------------------------------------------------
# The look is the design system's, not Forgejo's: one generated stylesheet holds
# every variant exactly as the site builds it, and `theme/talos-cloud.css` maps
# Forgejo's palette properties onto the tokens. The template in `theme/header.tmpl`
# is the hook Forgejo provides at the end of <head>; it reads the variant and
# mode the site mirrored into the `talos-cloud-theme` cookie.
THEME_DIR="src/apps/forgejo/theme"

for var in "$THEME_DIR/header.tmpl" "$THEME_DIR/talos-cloud.css" src/design-system/build.mjs; do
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

# --- the brand -------------------------------------------------------------
# Custom public img files override the image's own.
BRAND="src/design-system/assets/brand"
brand_assets=(
    "logo.svg=$BRAND/icon/favicon.svg"
    "favicon.svg=$BRAND/icon/favicon.svg"
    "favicon.png=$BRAND/icon/apple-touch-icon-180.png"
    "apple-touch-icon.png=$BRAND/icon/apple-touch-icon-180.png"
    "logo.png=$BRAND/icon/icon-512.png"
    "avatar_default.png=$BRAND/icon/icon-192.png"
)
brand_from_file=()
for asset in "${brand_assets[@]}"; do
    key="${asset%%=*}"
    path="${asset#*=}"
    if [ ! -f "$path" ]; then
        echo "Missing Forgejo brand asset: $path" >&2
        exit 1
    fi
    brand_from_file+=(--from-file="$key=$path")
done

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create configmap forgejo-theme \
    --from-file=header.tmpl="$THEME_DIR/header.tmpl" \
    --from-file=talos-cloud-tokens.css="$tokens_css" \
    --from-file=talos-cloud.css="$THEME_DIR/talos-cloud.css" \
    "${brand_from_file[@]}" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Forgejo theme and brand config"

# A subPath mount is not refreshed in a running pod, so a changed app.ini or a
# rebuilt theme only takes effect after a restart.
if kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" get deployment forgejo >/dev/null 2>&1; then
    kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" rollout restart deployment/forgejo >/dev/null
fi
