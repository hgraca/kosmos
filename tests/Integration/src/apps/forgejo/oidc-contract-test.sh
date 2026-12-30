#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "FORGEJO OIDC TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating forgejo OIDC contract"

bootstrap="src/apps/forgejo/scripts/register-oidc.sh"
render="src/apps/forgejo/scripts/render-config.sh"
template="src/apps/forgejo/config/app.ini.template"

echo "      - checking Keycloak is the only authentication source"
if ! grep -Fq 'openidConnect' "$bootstrap"; then
  fail "bootstrap.sh must register an OpenID Connect source"
fi
for flag in '--auto-discover-url' '--group-claim-name groups' '--admin-group' '--scopes'; do
  if ! grep -Fq -- "$flag" "$bootstrap"; then
    fail "bootstrap.sh must pass $flag"
  fi
done
if ! grep -Fq 'TALOS_CLOUD_ISSUER' "$bootstrap"; then
  fail "the discovery URL must come from TALOS_CLOUD_ISSUER, not a second literal"
fi
if ! grep -Fq '${ISSUER}/.well-known/openid-configuration' "$bootstrap"; then
  fail "the discovery URL must target the realm's public issuer"
fi
if ! grep -Fq 'openid email profile groups' "$bootstrap"; then
  fail "the groups scope must be requested — it is a client scope in the realm"
fi

echo "      - checking registration is idempotent"
if ! grep -Fq 'admin auth list' "$bootstrap"; then
  fail "register-oidc.sh must check for an existing source before adding one"
fi
if ! grep -Fq 'already exists' "$bootstrap"; then
  fail "register-oidc.sh must treat an existing source as success, not a failure"
fi
if ! grep -Fq 'update-oauth' "$bootstrap"; then
  fail "register-oidc.sh must converge an existing source with update-oauth"
fi

echo "      - checking app.ini disables local accounts"
if ! grep -Fq 'DISABLE_REGISTRATION = true' "$template"; then
  fail "app.ini must disable local registration"
fi
if ! grep -Fq 'ALLOW_ONLY_EXTERNAL_REGISTRATION = true' "$template"; then
  fail "app.ini must route sign-up through the external source"
fi
if ! grep -Fq 'ENABLE_AUTO_REGISTRATION = true' "$template"; then
  fail "app.ini must auto-register OIDC users"
fi
if ! grep -Fq 'OPENID_CONNECT_SCOPES = openid email profile' "$template"; then
  fail "app.ini must request the openid, email and profile scopes"
fi

echo "      - checking SSH is served with a stable external port"
for setting in 'START_SSH_SERVER = true' 'SSH_LISTEN_PORT = 22' 'SSH_PORT = 2222' 'SSH_DOMAIN = git.__DOMAIN__'; do
  if ! grep -Fq "$setting" "$template"; then
    fail "app.ini must set: $setting"
  fi
done
if grep -Fq 'DISABLE_SSH = true' "$template"; then
  fail "SSH must not be disabled"
fi

echo "      - checking the database is the shared postgres instance"
if ! grep -Fq 'DB_TYPE = postgres' "$template"; then
  fail "app.ini must use postgres"
fi
if ! grep -Fq 'HOST = postgresql:5432' "$template"; then
  fail "app.ini must point at the shared postgresql service"
fi

echo "      - checking no secret is committed in the template"
if ! grep -Fq '__DB_PASSWORD__' "$template"; then
  fail "the database password must stay a placeholder"
fi
if ! grep -Fq '__SECRET_KEY__' "$template"; then
  fail "the secret key must stay a placeholder"
fi
if ! grep -Fq '__INTERNAL_TOKEN__' "$template"; then
  fail "the internal token must stay a placeholder"
fi

echo "      - checking the render substitutes every placeholder"
# Derived from the template, so a placeholder added later is covered without
# anyone remembering to extend a list here.
placeholders="$(grep -o '__[A-Z_]*__' "$template" | sort -u)"
[ -n "$placeholders" ] || fail "the template carries no placeholders: the scan is broken"
for placeholder in $placeholders; do
  if ! grep -Fq "$placeholder" "$render"; then
    fail "render-config.sh does not substitute $placeholder"
  fi
done
if ! grep -Fq 'render-config.sh' "src/apps/forgejo/scripts/set-config.sh"; then
  fail "set-config.sh must render through render-config.sh"
fi

echo "    - forgejo OIDC contract is valid"

# ============================================================================
# ============================================================================
# The provider is named after the organisation, and the platform admin keeps the
# instance flag only while there is one organisation.
# ============================================================================
echo "      - checking the provider is named after the organisation"
if ! grep -Fq 'IDENTITY_NAME="${FORGEJO_IDENTITY_NAME:-TalosCloud}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the OIDC source must take its name from the organisation, defaulting to Talos Cloud"
fi
if ! grep -Fq -- '--name "${IDENTITY_NAME}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the source must be registered under that name — it is what the sign-in button shows"
fi

echo "      - checking the group mapping that grants administration"
if ! grep -Fq 'ADMIN_GROUP="${FORGEJO_ADMIN_GROUP:-${REALM}-admins}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the members of the platform organisation must reach the instance admin flag"
fi
if ! grep -Fq -- '--admin-group "${ADMIN_GROUP}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the admin group must be passed to the OIDC source"
fi

echo "      - checking every organisation's admin scope is mapped explicitly"
if ! grep -Fq -- '--group-team-map' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "each <org>-admins group must be mapped to its own organisation's Owners team"
fi
if ! grep -Fq -- '"${MAP_ARGS[@]}"' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the map must reach the forgejo admin auth command, not be computed and dropped"
fi
if ! grep -Fq 'TALOS_CLOUD_ISSUER' src/apps/forgejo/scripts/group-team-map.sh; then
  fail "the realm must come from TALOS_CLOUD_ISSUER, not a second literal"
fi
if ! grep -Fq '${AUTH_ORIGIN}/admin/realms/${REALM}/groups' src/apps/forgejo/scripts/group-team-map.sh; then
  fail "the admin groups must be read from the issuer's realm, not a list committed here"
fi
if ! grep -Fq 'group-team-map.sh' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the map must be built by a script that can be exercised on its own"
fi
if grep -Fq -- '--dyn-group-maps' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the mapping must be enumerated, never patterned: a later organisation could match another's entry"
fi
if grep -Fq -- '--group-team-map-removal' src/apps/forgejo/scripts/register-oidc.sh; then
  fail "the mapping must only add: removal would strip the teams the seed grants"
fi

map_filter="src/apps/forgejo/scripts/group-team-map.jq"
if [ ! -f "$map_filter" ]; then
  fail "the group-to-team filter is missing"
fi
map_fixture='[{"name":"talos-cloud-users"},{"name":"talos-cloud-admins"},
              {"name":"acme-users"},{"name":"acme-admins"},
              {"name":"zeta-users"},{"name":"zeta-admins"}]'
map_expected='{"acme-admins":{"acme":["Owners"]},"talos-cloud-admins":{"talos-cloud":["Owners"]},"zeta-admins":{"zeta":["Owners"]}}'
map_actual="$(jq -c -f "$map_filter" <<<"${map_fixture}")"
if [ "${map_actual}" != "${map_expected}" ]; then
  fail "each declared <org>-admins group must map to its own organisation's Owners team — got ${map_actual}"
fi
if ! jq -e 'to_entries | all(.key as $k | (.value | keys) == [($k | sub("-admins$"; ""))])' \
  <<<"${map_actual}" >/dev/null; then
  fail "a group must map to its own organisation and never to another's"
fi
if [ "$(jq -c -f "$map_filter" <<<'[]')" != '{}' ]; then
  fail "a realm with no organisations must yield an empty map, never a wildcard"
fi

map_script="src/apps/forgejo/scripts/group-team-map.sh"
if [ ! -x "$map_script" ]; then
  fail "the group-to-team map must be an executable script"
fi
stub_dir="$(mktemp -d)"
trap 'rm -rf "$stub_dir"' EXIT
mkdir -p "$stub_dir/page" "$stub_dir/fail"
cat >"$stub_dir/page/curl" <<'STUB'
#!/usr/bin/env bash
url=""
for arg in "$@"; do case "${arg}" in http*) url="${arg}" ;; esac; done
case "${url}" in
  *token*) printf '{"access_token":"token"}' ;;
  *first=200\&*) printf '[{"name":"acme-admins"},{"name":"acme-users"}]' ;;
  *) jq -nc '[range(0;200) | {name: ("u" + (. | tostring) + "-users")}]' ;;
esac
STUB
cat >"$stub_dir/fail/curl" <<'STUB'
#!/usr/bin/env bash
url=""
for arg in "$@"; do case "${arg}" in http*) url="${arg}" ;; esac; done
case "${url}" in *token*) printf '{"access_token":"token"}' ;; *) exit 22 ;; esac
STUB
chmod +x "$stub_dir/page/curl" "$stub_dir/fail/curl"

paged="$(PATH="$stub_dir/page:$PATH" "$map_script")"
if [ "$(jq -r 'keys | join(",")' <<<"${paged}")" != "acme-admins" ]; then
  fail "an organisation past the first page of the realm must still be mapped — got ${paged}"
fi
PATH="$stub_dir/fail:$PATH" "$map_script" >/dev/null 2>"$stub_dir/err" || true
if ! grep -Fq 'FATAL: cannot read the realm' "$stub_dir/err"; then
  fail "an unreadable realm must fail the map with a FATAL:, never ship a partial one"
fi

echo "      - checking the sign-in page offers no local login"
if ! grep -Fq 'ENABLE_INTERNAL_SIGNIN = false' src/apps/forgejo/config/app.ini.template; then
  fail "the forge must not offer a username/password form — every user signs in through the identity provider"
fi

echo "      - checking an unauthenticated visit reaches the identity provider"
if ! grep -Fq 'LANDING_PAGE = login' src/apps/forgejo/config/app.ini.template; then
  fail "the forge landing page must be the sign-in flow, so a signed-in browser lands logged in"
fi
redirect_manifest="src/apps/forgejo/k8s/login-redirect.yaml"
if [ ! -f "$redirect_manifest" ]; then
  fail "the proxy redirect for the forge's sign-in route is missing"
fi
if ! grep -Fq 'kind: Middleware' "$redirect_manifest" || ! grep -Fq 'redirectRegex' "$redirect_manifest"; then
  fail "the sign-in route must be redirected by a Traefik Middleware"
fi
if ! grep -Fq 'permanent: false' "$redirect_manifest"; then
  fail "the sign-in redirect must not be cached permanently"
fi
if ! grep -Fq 'name: forgejo-login-redirect' "$redirect_manifest" || ! grep -Fq 'namespace: talos-cloud' "$redirect_manifest"; then
  fail "the middleware must be named forgejo-login-redirect in talos-cloud — that is the name the ingress references"
fi
if ! grep -Fq 'user/login' "$redirect_manifest" || ! grep -Fq 'user/oauth2/' "$redirect_manifest"; then
  fail "the redirect must send the forge's sign-in route to the OIDC source"
fi
if ! grep -Fq '(\?.*)?$' "$redirect_manifest"; then
  fail "the redirect regex must capture the query so redirect_to survives"
fi
if ! grep -Fq '$1' "$redirect_manifest"; then
  fail "the redirect must carry the query (redirect_to) through"
fi
if ! grep -Fq 'user/oauth2/${FORGEJO_IDENTITY_NAME}' "$redirect_manifest"; then
  fail "the redirect must target the OIDC source name the registration uses"
fi
if ! grep -Fq 'git\.${PLATFORM_DOMAIN_RE}/user/login' "$redirect_manifest"; then
  fail "the redirect regex must match the derived domain"
fi
rendered_redirect="$(FORGEJO_IDENTITY_NAME=TalosCloud PLATFORM_DOMAIN=talos-cloud.local PLATFORM_DOMAIN_RE='talos-cloud\.local' envsubst '$FORGEJO_IDENTITY_NAME $PLATFORM_DOMAIN $PLATFORM_DOMAIN_RE' < "$redirect_manifest")"
if ! grep -Fq 'https://git\.talos-cloud\.local/user/login' <<<"$rendered_redirect"; then
  fail "the rendered redirect regex must match the platform domain"
fi
if ! grep -Fq 'https://git.talos-cloud.local/user/oauth2/TalosCloud' <<<"$rendered_redirect"; then
  fail "the rendered redirect must carry the identity source name"
fi
if grep -Fq 'FORGEJO_IDENTITY_NAME' <<<"$rendered_redirect"; then
  fail "the identity source placeholder must be substituted in the manifest pipeline"
fi
if ! grep -Fq 'https://git.talos-cloud.local/user/oauth2/TalosCloud$1' \
  gitops/local/manifests/talos-cloud/forgejo/kustomization.yaml; then
  fail "the local GitOps overlay must resolve the identity source name in the sign-in redirect"
fi
if ! grep -Fq 'talos-cloud-forgejo-login-redirect@kubernetescrd' src/apps/forgejo/k8s/ingress.yaml; then
  fail "the forge ingress must attach the sign-in redirect middleware"
fi
if ! grep -Fq 'talos-cloud-security-headers@kubernetescrd' src/apps/forgejo/k8s/ingress.yaml; then
  fail "the forge ingress must keep the platform security headers"
fi

echo "      - checking a malformed issuer is refused before the poll"
if out="$(TALOS_CLOUD_ISSUER=https://auth.example.com bash "$bootstrap" 2>&1)"; then
  fail "register-oidc.sh must refuse an issuer that names no realm"
fi
case "$out" in
  *"must be a realm issuer"*) ;;
  *) fail "the refusal must name the issuer shape, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER=/realms/talos-cloud bash "$bootstrap" 2>&1)"; then
  fail "register-oidc.sh must refuse an issuer with no scheme"
fi
case "$out" in
  *"must be an absolute URL"*) ;;
  *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER=/realms/talos-cloud bash src/apps/forgejo/scripts/group-team-map.sh 2>&1)"; then
  fail "group-team-map.sh must refuse an issuer with no scheme"
fi
case "$out" in
  *"must be an absolute URL"*) ;;
  *) fail "the map helper must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/realms/talos-cloud?x=1' bash "$bootstrap" 2>&1)"; then
  fail "register-oidc.sh must refuse an issuer carrying a query"
fi
case "$out" in
  *"query or fragment"*) ;;
  *) fail "the refusal must name the query rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='ftp://auth.talos-cloud.local/realms/talos-cloud' bash "$bootstrap" 2>&1)"; then
  fail "register-oidc.sh must refuse a non-http(s) issuer"
fi
case "$out" in
  *"must be an absolute URL"*) ;;
  *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/a/../realms/talos-cloud' bash "$bootstrap" 2>&1)"; then
  fail "register-oidc.sh must refuse dot segments"
fi
case "$out" in
  *"dot segments"*) ;;
  *) fail "the refusal must name the dot-segment rule, got: $out" ;;
esac
if ! grep -Fq 'AUTH_ORIGIN="${ISSUER%/realms/${REALM}}"' src/apps/forgejo/scripts/group-team-map.sh; then
  fail "the map helper must strip only the final realm suffix"
fi

echo "      - checking the seeder gives every user an organisation"
SEED="src/scripts/seed-platform.sh"
if ! grep -Fq 'org="${member}-org"' "$SEED"; then
  fail "the seed must create one organisation per user, suffixed because Forgejo shares the user namespace"
fi
if ! grep -Fq '/api/v1/admin/users/${member}/orgs' "$SEED"; then
  fail "the organisation must be created under the user, so that user owns it"
fi
