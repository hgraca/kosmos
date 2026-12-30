#!/usr/bin/env bash
# The console's same-origin sign-in layer: env-rendered discovery and nginx
# routes for Keycloak mode, and the default inbuxa mode keeping the current
# direct Inbuxa-OAuth sign-in.

set -euo pipefail

fail() {
  echo "INBUXA ADMIN SSO TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the inbuxa-admin same-origin sign-in layer"

APP="src/apps/inbuxa-admin"
SCRIPT="$APP/app/entrypoint/50-inbuxa-admin-sso.sh"
DOCKERFILE="$APP/Dockerfile"
for f in "$SCRIPT" "$DOCKERFILE"; do
  [ -f "$f" ] || fail "missing $f"
done
[ -x "$SCRIPT" ] || fail "$SCRIPT must be executable"
sh -n "$SCRIPT" || fail "$SCRIPT must be valid POSIX shell"

[ "$(grep -Fc 'include      /tmp/inbuxa-admin/sso.conf;' "$DOCKERFILE")" -ge 1 ] ||
  fail "the image must include the generated sso.conf in default.conf"
grep -Fq '/docker-entrypoint.d/50-inbuxa-admin-sso.sh' "$DOCKERFILE" ||
  fail "the image must install the SSO entrypoint script"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

echo "      - rendering the keycloak-mode discovery and nginx include"
kc="$tmpdir/keycloak"
mkdir -p "$kc"
RUNTIME_DIR="$kc" \
  API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  INBUXA_ADMIN_AUTH_MODE="keycloak" \
  KEYCLOAK_ISSUER="https://auth.demo.talos-cloud.eu/realms/talos-cloud" \
  INBUXA_UPSTREAM_URL="http://inbuxa.talos-cloud.svc.cluster.local:8080" \
  NGINX_RESOLVER="10.43.0.10" \
  "$SCRIPT" >/dev/null

discovery="$kc/discovery.json"
conf="$kc/sso.conf"
[ -f "$discovery" ] || fail "keycloak mode must write the discovery document"
[ -f "$conf" ] || fail "keycloak mode must write sso.conf"

jq -e '.issuer == "https://auth.demo.talos-cloud.eu/realms/talos-cloud" and
  .authorization_endpoint == "https://mail-admin.demo.talos-cloud.eu/oauth/authorize" and
  .token_endpoint == "https://mail-admin.demo.talos-cloud.eu/oauth/token" and
  .end_session_endpoint == "https://mail-admin.demo.talos-cloud.eu/oauth/logout" and
  .scopes_supported == ["openid", "email", "profile", "offline_access"]' \
  "$discovery" >/dev/null ||
  fail "the discovery document must name the Keycloak issuer and same-origin endpoints"

grep -Fq 'alias ' "$conf" && grep -Fq "$discovery" "$conf" ||
  fail "the discovery location must serve the generated discovery document"
grep -Fq 'location = /.well-known/openid-configuration {' "$conf" ||
  fail "the discovery document must be served on the console host"
grep -Fq 'include /etc/nginx/inbuxa/security-headers.conf;' "$conf" &&
  grep -Fq "include $kc/csp.conf;" "$conf" ||
  fail "the discovery location must keep the security headers and CSP"
grep -Fq 'default_type application/json;' "$conf" ||
  fail "the discovery response must be JSON"

echo "      - checking /oauth/authorize forwards Keycloak params without prompt/theme"
auth_block="$(awk '/location = \/oauth\/authorize \{/,/^\}/' "$conf")"
for param in response_type client_id redirect_uri code_challenge code_challenge_method state scope login_hint nonce; do
  grep -Fq "\$arg_$param" <<<"$auth_block" ||
    fail "/oauth/authorize must forward $param"
done
grep -Fq 'set $authorize_extra "";' <<<"$auth_block" &&
  grep -Fq 'set $authorize_extra "$authorize_extra&nonce=$arg_nonce";' <<<"$auth_block" ||
  fail "/oauth/authorize must append optional nonce and login_hint"
for param in prompt theme; do
  if grep -Fq "\$arg_$param" <<<"$auth_block"; then
    fail "/oauth/authorize must drop $param"
  fi
done
grep -Fq 'return 302 "https://auth.demo.talos-cloud.eu/realms/talos-cloud/protocol/openid-connect/auth?' <<<"$auth_block" ||
  fail "/oauth/authorize must redirect to Keycloak's authorization endpoint"
if grep -Eq 'prompt=|theme=' "$conf"; then
  fail "the generated include must not carry prompt or theme params"
fi

echo "      - checking /oauth/token and /oauth/logout map to Keycloak"
token_block="$(awk '/location = \/oauth\/token \{/,/^\}/' "$conf")"
grep -Fq 'proxy_pass $kc_token;' <<<"$token_block" ||
  fail "/oauth/token must proxy Keycloak's token endpoint"
grep -Fq 'proxy_set_header Host auth.demo.talos-cloud.eu;' <<<"$token_block" &&
  grep -Fq 'proxy_ssl_server_name on;' <<<"$token_block" &&
  grep -Fq 'proxy_ssl_name auth.demo.talos-cloud.eu;' <<<"$token_block" &&
  grep -Fq 'proxy_ssl_verify on;' <<<"$token_block" &&
  grep -Fq 'proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;' <<<"$token_block" ||
  fail "/oauth/token must speak verified HTTPS to the issuer host"
grep -Fq 'proxy_set_header Authorization $http_authorization;' <<<"$token_block" ||
  fail "/oauth/token must preserve Authorization"
grep -Fq 'https://auth.demo.talos-cloud.eu/realms/talos-cloud/protocol/openid-connect/token' "$conf" ||
  fail "the token endpoint must be the issuer's token endpoint"
logout_block="$(awk '/location = \/oauth\/logout \{/,/^\}/' "$conf")"
grep -Fq 'return 302 "https://auth.demo.talos-cloud.eu/realms/talos-cloud/protocol/openid-connect/logout?' <<<"$logout_block" &&
  grep -Fq 'client_id=$arg_client_id' <<<"$logout_block" &&
  grep -Fq 'post_logout_redirect_uri=$arg_post_logout_redirect_uri' <<<"$logout_block" ||
  fail "/oauth/logout must forward to Keycloak end-session with client and post-logout redirect"
grep -Fq 'https://auth.demo.talos-cloud.eu/realms/talos-cloud/protocol/openid-connect/logout' "$conf" ||
  fail "the logout endpoint must be the issuer's end-session endpoint"

echo "      - checking the Inbuxa API paths are proxied but the SPA routes are not"
grep -Fq 'set $inbuxa_origin "http://inbuxa.talos-cloud.svc.cluster.local:8080";' "$conf" ||
  fail "the API proxy must target the readiness-gated inbuxa Service"
for location in '^~ /api/' '^~ /jmap' '^~ /auth/' '^~ /healthz/' '^~ /scim/' '^~ /logo'; do
  grep -Fq "location $location {" "$conf" ||
    fail "missing the Inbuxa proxy location for $location"
done
[ "$(grep -Fc 'proxy_pass $inbuxa_origin;' "$conf")" -eq 6 ] ||
  fail "every Inbuxa API location must proxy to the inbuxa Service"
[ "$(grep -Fc 'proxy_set_header Authorization $http_authorization;' "$conf")" -ge 7 ] ||
  fail "the proxies must preserve Authorization"
[ "$(grep -Fc 'client_max_body_size 0;' "$conf")" -ge 6 ] ||
  fail "the proxies must preserve request bodies without a 1m limit"
if grep -Eq 'location.*(/login|/oauth/callback)' "$conf"; then
  fail "/login and /oauth/callback must stay console SPA routes"
fi
if grep -Fq 'proxy_pass $inbuxa_origin' <(awk '/location = \/oauth\/authorize/,/^\}/' "$conf"); then
  fail "/oauth/authorize must not be proxied to Inbuxa in keycloak mode"
fi

echo "      - checking the default inbuxa mode keeps the current sign-in"
inbuxa="$tmpdir/inbuxa"
mkdir -p "$inbuxa"
cat > "$tmpdir/api-base.sh" <<'EOF'
#!/bin/sh
printf '%s' "$API_BASE_URL" > "$RUNTIME_DIR/effective-api-base"
EOF
chmod +x "$tmpdir/api-base.sh"
printf '<head></head>\n' > "$tmpdir/index.html"
RUNTIME_DIR="$inbuxa" \
  INDEX_HTML="$tmpdir/index.html" \
  API_BASE_SCRIPT="$tmpdir/api-base.sh" \
  API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  INBUXA_PUBLIC_URL="https://mail.demo.talos-cloud.eu" \
  "$SCRIPT" >/dev/null
[ "$(cat "$inbuxa/effective-api-base")" = "https://mail.demo.talos-cloud.eu" ] ||
  fail "default mode must point the console at INBUXA_PUBLIC_URL, as before the cutover"
[ ! -e "$inbuxa/discovery.json" ] ||
  fail "default mode must not serve a Keycloak discovery document"
if grep -Eq '^[[:space:]]*(location|proxy_pass|return)\b' "$inbuxa/sso.conf"; then
  fail "default mode must leave the same-origin layer disabled"
fi

echo "      - checking a bad mode or missing issuer stops the container"
if RUNTIME_DIR="$tmpdir/bad" API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  INBUXA_ADMIN_AUTH_MODE="broken" "$SCRIPT" >/dev/null 2>&1; then
  fail "an unknown auth mode must fail"
fi
if RUNTIME_DIR="$tmpdir/noissuer" API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  INBUXA_ADMIN_AUTH_MODE="keycloak" "$SCRIPT" >/dev/null 2>&1; then
  fail "keycloak mode without an issuer must fail"
fi
if RUNTIME_DIR="$tmpdir/httpissuer" API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  INBUXA_ADMIN_AUTH_MODE="keycloak" \
  KEYCLOAK_ISSUER="http://auth.demo.talos-cloud.eu/realms/talos-cloud" \
  "$SCRIPT" >/dev/null 2>&1; then
  fail "keycloak mode must refuse a cleartext http issuer"
fi
if RUNTIME_DIR="$tmpdir/nowriter" API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  INBUXA_PUBLIC_URL="https://mail.demo.talos-cloud.eu" \
  API_BASE_SCRIPT="$tmpdir/missing-api-base.sh" INDEX_HTML="$tmpdir/index.html" \
  INBUXA_ADMIN_AUTH_MODE="inbuxa" "$SCRIPT" >/dev/null 2>&1; then
  fail "default mode without the api-base writer must fail loudly"
fi
if RUNTIME_DIR="$tmpdir/noindex" API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  INBUXA_PUBLIC_URL="https://mail.demo.talos-cloud.eu" \
  API_BASE_SCRIPT="$tmpdir/api-base.sh" INDEX_HTML="$tmpdir/missing-index.html" \
  INBUXA_ADMIN_AUTH_MODE="inbuxa" "$SCRIPT" >/dev/null 2>&1; then
  fail "default mode without index.html must fail loudly"
fi
if RUNTIME_DIR="$tmpdir/newline-base" INBUXA_ADMIN_AUTH_MODE="keycloak" \
  KEYCLOAK_ISSUER="https://auth.demo.talos-cloud.eu/realms/talos-cloud" \
  API_BASE_URL=$'https://mail-admin.demo.talos-cloud.eu\nlocation /evil { return 200; }' \
  "$SCRIPT" >/dev/null 2>&1; then
  fail "a multi-line API_BASE_URL must fail rather than inject nginx directives"
fi
if RUNTIME_DIR="$tmpdir/newline-issuer" INBUXA_ADMIN_AUTH_MODE="keycloak" \
  API_BASE_URL="https://mail-admin.demo.talos-cloud.eu" \
  KEYCLOAK_ISSUER=$'https://auth.demo.talos-cloud.eu/realms/talos-cloud\nlocation /evil { return 200; }' \
  "$SCRIPT" >/dev/null 2>&1; then
  fail "a multi-line issuer must fail rather than inject nginx directives"
fi

echo "    - inbuxa-admin same-origin sign-in layer is valid"
