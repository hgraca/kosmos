#!/usr/bin/env bash
# Renders the realm template with the real secrets and applies it as a
# ConfigMap. The template is committed; the rendered JSON never is.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

rendered="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-realm.XXXXXX.json")"
tokens_css="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-tokens.XXXXXX.css")"
footer_rendered="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-footer.XXXXXX.ftl")"
trap 'rm -f "$rendered" "$tokens_css" "$footer_rendered"' EXIT

# The secrets and the environment-dependent realm attributes are injected there,
# not in the committed template.
src/apps/keycloak/scripts/render-realm.sh "$rendered"

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create configmap keycloak-realm --from-file=realm.json="$rendered" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -


echo "Added Keycloak realm config"

# --- the login and account themes ------------------------------------------
# The palette is generated from the design system, never committed: one file
# holding every variant, exactly as the site builds it. Keycloak reads a theme
# as a directory, so the ConfigMap's flat keys are mounted back into
# {login,account}/{theme.properties,resources/{css,js}} by k8s/keycloak.yaml.
LOGIN_DIR="src/apps/keycloak/theme/login"
ACCOUNT_DIR="src/apps/keycloak/theme/account"

for var in "$LOGIN_DIR/theme.properties" \
    "$LOGIN_DIR/footer.ftl" \
    "$LOGIN_DIR/resources/css/talos-cloud.css" \
    "$ACCOUNT_DIR/theme.properties" \
    "$ACCOUNT_DIR/resources/css/talos-cloud.css" \
    "$LOGIN_DIR/resources/js/talos-cloud-theme.js" \
    src/design-system/build.mjs; do
    if [ ! -f "$var" ]; then
        echo "Missing theme file: $var" >&2
        exit 1
    fi
done

if ! command -v node >/dev/null 2>&1; then
    echo "node is required to generate the theme design tokens" >&2
    exit 1
fi
sed "s|__DOMAIN__|${PLATFORM_DOMAIN}|g" "$LOGIN_DIR/footer.ftl" > "$footer_rendered"

node src/design-system/build.mjs --out "$tokens_css" >/dev/null || {
    echo "Could not generate the design tokens for the keycloak themes" >&2
    exit 1
}

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create configmap keycloak-theme \
    --from-file=tokens.css="$tokens_css" \
    --from-file=theme.js="$LOGIN_DIR/resources/js/talos-cloud-theme.js" \
    --from-file=login.properties="$LOGIN_DIR/theme.properties" \
    --from-file=login-footer.ftl="$footer_rendered" \
    --from-file=login.css="$LOGIN_DIR/resources/css/talos-cloud.css" \
    --from-file=account.properties="$ACCOUNT_DIR/theme.properties" \
    --from-file=account.css="$ACCOUNT_DIR/resources/css/talos-cloud.css" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Keycloak theme config"
