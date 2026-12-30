#!/bin/sh
# Same-origin sign-in layer for the console, written at container start.
#
# The console discovers OAuth at <api-base>/.well-known/openid-configuration.
# With INBUXA_ADMIN_AUTH_MODE=keycloak it discovers Keycloak's issuer through
# this host, and the browser's code+PKCE flow goes through /oauth/* here while
# the Inbuxa API stays proxied to the in-cluster Service. In the default
# `inbuxa` mode the console keeps talking to the mail host directly, exactly
# as before the SSO cutover.
set -eu

dir=${RUNTIME_DIR:-/tmp/inbuxa-admin}
html=${INDEX_HTML:-/usr/share/nginx/html/index.html}
api_base_script=${API_BASE_SCRIPT:-/docker-entrypoint.d/40-api-base-url.sh}
mode=${INBUXA_ADMIN_AUTH_MODE:-inbuxa}
console_base=${API_BASE_URL:-}
inbuxa_public=${INBUXA_PUBLIC_URL:-}
upstream=${INBUXA_UPSTREAM_URL:-http://inbuxa.talos-cloud.svc.cluster.local:8080}
issuer=${KEYCLOAK_ISSUER:-${AUTH_ISSUER:-}}

fail() { echo "inbuxa-admin sso: $*" >&2; exit 1; }

single_line() {
  [ "$(printf '%s' "$1" | tr -d '\r\n')" = "$1" ]
}

valid_origin() {
  single_line "$1" &&
    printf '%s' "$1" | grep -Eq \
      '^https?://([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*|\[[0-9a-fA-F:.]+\])(:[0-9]{1,5})?$'
}

valid_issuer() {
  single_line "$1" &&
    printf '%s' "$1" | grep -Eq \
      '^https://([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*)(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$'
}

console_base=${console_base%/}
issuer=${issuer%/}
upstream=${upstream%/}

mkdir -p "$dir"

case "$mode" in
  inbuxa)
    # Current Inbuxa-OAuth behaviour until the SSO cutover: the entrypoint's
    # own 40-api-base-url.sh points the console at the mail host, with no
    # same-origin layer.
    effective_api=${inbuxa_public:-$console_base}
    effective_api=${effective_api%/}
    [ -n "$effective_api" ] ||
      fail "INBUXA_PUBLIC_URL (or API_BASE_URL) is required in inbuxa mode"
    valid_origin "$effective_api" ||
      fail "INBUXA_PUBLIC_URL/API_BASE_URL '$effective_api' is not an http(s) origin"
    [ -x "$api_base_script" ] ||
      fail "the upstream api-base writer is not executable: $api_base_script"
    [ -r "$html" ] || fail "index.html is not readable: $html"
    API_BASE_URL="$effective_api" INDEX_HTML="$html" RUNTIME_DIR="$dir" "$api_base_script"
    rm -f "$dir/discovery.json"
    printf '%s\n' \
      '# Keycloak sign-in disabled (INBUXA_ADMIN_AUTH_MODE=inbuxa).' \
      '# The console talks to the mail host directly, as before the cutover.' \
      > "$dir/sso.conf"
    echo "inbuxa-admin sso: mode=inbuxa api-base=${effective_api:-unset}"
    ;;
  keycloak)
    [ -n "$console_base" ] || fail "API_BASE_URL is required in keycloak mode"
    valid_origin "$console_base" || fail "'$console_base' is not an http(s) origin"
    [ -n "$issuer" ] || fail "KEYCLOAK_ISSUER (or AUTH_ISSUER) is required in keycloak mode"
    valid_issuer "$issuer" || fail "'$issuer' is not an https issuer URL"
    valid_origin "$upstream" || fail "'$upstream' is not an http(s) origin"

    issuer_origin=$(printf '%s' "$issuer" | sed -E 's#^(https?://[^/]+).*#\1#')
    issuer_host=${issuer_origin#*://}
    kc_auth="$issuer/protocol/openid-connect/auth"
    kc_token="$issuer/protocol/openid-connect/token"
    kc_logout="$issuer/protocol/openid-connect/logout"

    resolver=${NGINX_RESOLVER:-}
    if [ -z "$resolver" ]; then
      resolver=$(awk '$1 == "nameserver" { print $2; exit }' /etc/resolv.conf 2>/dev/null || true)
    fi
    resolver=${resolver:-127.0.0.1}
    single_line "$resolver" &&
      printf '%s' "$resolver" | grep -Eq '^[0-9a-fA-F:.]+$' ||
      fail "resolver '$resolver' is not an IP address"

    cat > "$dir/discovery.json" <<EOF
{
  "issuer": "$issuer",
  "authorization_endpoint": "$console_base/oauth/authorize",
  "token_endpoint": "$console_base/oauth/token",
  "end_session_endpoint": "$console_base/oauth/logout",
  "response_types_supported": ["code"],
  "grant_types_supported": ["authorization_code", "refresh_token"],
  "code_challenge_methods_supported": ["S256"],
  "token_endpoint_auth_methods_supported": ["none"],
  "scopes_supported": ["openid", "email", "profile", "offline_access"]
}
EOF

    cat > "$dir/sso.conf" <<EOF
# Generated at container start by 50-inbuxa-admin-sso.sh; do not edit.
resolver $resolver valid=10s ipv6=off;
set \$inbuxa_origin "$upstream";
set \$kc_auth "$kc_auth";
set \$kc_token "$kc_token";
set \$kc_logout "$kc_logout";

location = /.well-known/openid-configuration {
    alias $dir/discovery.json;
    default_type application/json;
    add_header Cache-Control "no-cache";
    include /etc/nginx/inbuxa/security-headers.conf;
    include $dir/csp.conf;
}

location = /oauth/authorize {
    set \$authorize_extra "";
    if (\$arg_login_hint) {
        set \$authorize_extra "\$authorize_extra&login_hint=\$arg_login_hint";
    }
    if (\$arg_nonce) {
        set \$authorize_extra "\$authorize_extra&nonce=\$arg_nonce";
    }
    return 302 "$kc_auth?response_type=\$arg_response_type&client_id=\$arg_client_id&redirect_uri=\$arg_redirect_uri&code_challenge=\$arg_code_challenge&code_challenge_method=\$arg_code_challenge_method&state=\$arg_state&scope=\$arg_scope\$authorize_extra";
}

location = /oauth/token {
    client_max_body_size 0;
    proxy_http_version 1.1;
    proxy_set_header Host $issuer_host;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header Authorization \$http_authorization;
    proxy_ssl_server_name on;
    proxy_ssl_name $issuer_host;
    proxy_ssl_verify on;
    proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
    proxy_ssl_verify_depth 3;
    proxy_pass \$kc_token;
}

location = /oauth/logout {
    if (\$arg_post_logout_redirect_uri) {
        return 302 "$kc_logout?client_id=\$arg_client_id&post_logout_redirect_uri=\$arg_post_logout_redirect_uri";
    }
    return 302 "$kc_logout?client_id=\$arg_client_id&post_logout_redirect_uri=$console_base/login";
}
EOF

    for location in '^~ /api/' '^~ /jmap' '^~ /auth/' '^~ /healthz/' '^~ /scim/' '^~ /logo'; do
      printf '\nlocation %s {\n' "$location" >> "$dir/sso.conf"
      cat >> "$dir/sso.conf" <<'EOF'
    client_max_body_size 0;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header Authorization $http_authorization;
    proxy_pass $inbuxa_origin;
}
EOF
    done
    echo "inbuxa-admin sso: mode=keycloak issuer=$issuer upstream=$upstream"
    ;;
  *)
    fail "INBUXA_ADMIN_AUTH_MODE must be inbuxa or keycloak, got '$mode'"
    ;;
esac
