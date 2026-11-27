#!/usr/bin/env bash
# Renders the realm template with the real secrets and applies it as a
# ConfigMap. The template is committed; the rendered JSON never is.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
TEMPLATE="src/apps/keycloak/config/kosmos-realm.json"

for var in KEYCLOAK_ADMIN_USERNAME KEYCLOAK_ADMIN_PASSWORD KEYCLOAK_ADMIN_EMAIL \
    KEYCLOAK_REALM_ADMIN_USERNAME KEYCLOAK_REALM_ADMIN_EMAIL KEYCLOAK_REALM_ADMIN_PASSWORD \
    KEYCLOAK_USER_USERNAME KEYCLOAK_USER_PASSWORD KEYCLOAK_USER_EMAIL \
    KEYCLOAK_USER2_USERNAME KEYCLOAK_USER2_PASSWORD KEYCLOAK_USER2_EMAIL \
    FORGEJO_OIDC_CLIENT_SECRET OAUTH2_PROXY_CLIENT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

if [ ! -f "$TEMPLATE" ]; then
    echo "Missing realm template: $TEMPLATE" >&2
    exit 1
fi

# Development runs on guessable credentials: every declared user's password is
# its own username, so nothing in the environment has to be looked up. Any other
# environment takes the secrets from .env.
KOSMOS_ENV="${KOSMOS_ENV:-dev}"
if [ "$KOSMOS_ENV" = "dev" ]; then
    realm_admin_password="$KEYCLOAK_REALM_ADMIN_USERNAME"
    user_password="$KEYCLOAK_USER_USERNAME"
    user2_password="$KEYCLOAK_USER2_USERNAME"
else
    realm_admin_password="$KEYCLOAK_REALM_ADMIN_PASSWORD"
    user_password="$KEYCLOAK_USER_PASSWORD"
    user2_password="$KEYCLOAK_USER2_PASSWORD"
fi

# Signing up creates accounts with no verification and no throttle, so the portal
# may only offer it where that is acceptable: development, unless a deployment
# says otherwise. The secret is what turns the route on, and its absence is what
# turns it off.
signup_enabled="${SIGNUP_ENABLED:-}"
if [ -z "${signup_enabled}" ]; then
    if [ "${KOSMOS_ENV}" = "dev" ]; then signup_enabled=true; else signup_enabled=false; fi
fi
if [ "${signup_enabled}" = "true" ]; then
    case "${KEYCLOAK_SIGNUP_CLIENT_SECRET:-}" in
        CHANGE_ME*)
            echo "KEYCLOAK_SIGNUP_CLIENT_SECRET still holds its template value" >&2
            exit 1
            ;;
    esac
    if [ -z "${KEYCLOAK_SIGNUP_CLIENT_SECRET:-}" ]; then
        [ "${KOSMOS_ENV}" = "dev" ] || {
            echo "KEYCLOAK_SIGNUP_CLIENT_SECRET must be set in .env" >&2
            exit 1
        }
        echo "WARN: the sign-up client uses the development secret; set KEYCLOAK_SIGNUP_CLIENT_SECRET" >&2
        KEYCLOAK_SIGNUP_CLIENT_SECRET="signup-dev-secret"
    fi
fi

rendered="$(mktemp "${TMPDIR:-/tmp}/kosmos-realm.XXXXXX.json")"
tokens_css="$(mktemp "${TMPDIR:-/tmp}/kosmos-tokens.XXXXXX.css")"
trap 'rm -f "$rendered" "$tokens_css"' EXIT

jq \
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
    --arg signup_secret "${KEYCLOAK_SIGNUP_CLIENT_SECRET:-}" \
    '.users[0].username = $admin_username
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
     | (.clients[] | select(.clientId == "signup") | .secret) = $signup_secret' "$TEMPLATE" > "$rendered" || {
    echo "Could not render ${TEMPLATE} with jq" >&2
    exit 1
}

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create configmap keycloak-realm --from-file=kosmos-realm.json="$rendered" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

# The portal holds this secret and nothing else needs it: the sign-up client's
# service account is what creates a person's account. Without it the route answers
# 404, so a disabled environment must not leave an earlier one behind.
if [ "${signup_enabled}" = "true" ]; then
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic signup-oauth \
        --from-literal=kc-client-id=signup \
        --from-literal=kc-client-secret="${KEYCLOAK_SIGNUP_CLIENT_SECRET}" \
        --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
else
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" delete secret signup-oauth \
        --ignore-not-found=true >/dev/null
    echo "Sign-up is disabled in ${KOSMOS_ENV}; its client is left unconfigured"
fi

echo "Added Keycloak realm config"

# --- the login and account themes ------------------------------------------
# The palette is generated from the design system, never committed: one file
# holding every variant, exactly as the site builds it. Keycloak reads a theme
# as a directory, so the ConfigMap's flat keys are mounted back into
# {login,account}/{theme.properties,resources/{css,js}} by k8s/keycloak.yaml.
LOGIN_DIR="src/apps/keycloak/theme/login"
ACCOUNT_DIR="src/apps/keycloak/theme/account"

for var in "$LOGIN_DIR/theme.properties" \
    "$LOGIN_DIR/resources/css/kosmos.css" \
    "$ACCOUNT_DIR/theme.properties" \
    "$ACCOUNT_DIR/resources/css/kosmos.css" \
    "$LOGIN_DIR/resources/js/kosmos-theme.js" \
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
node src/design-system/build.mjs --out "$tokens_css" >/dev/null || {
    echo "Could not generate the design tokens for the keycloak themes" >&2
    exit 1
}

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create configmap keycloak-theme \
    --from-file=tokens.css="$tokens_css" \
    --from-file=theme.js="$LOGIN_DIR/resources/js/kosmos-theme.js" \
    --from-file=login.properties="$LOGIN_DIR/theme.properties" \
    --from-file=login.css="$LOGIN_DIR/resources/css/kosmos.css" \
    --from-file=account.properties="$ACCOUNT_DIR/theme.properties" \
    --from-file=account.css="$ACCOUNT_DIR/resources/css/kosmos.css" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Keycloak theme config"
