#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "KEYCLOAK REALM TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the keycloak realm template"

TEMPLATE="src/apps/keycloak/config/realm.json"
RENDER="src/apps/keycloak/scripts/render-realm.sh"
CONFIG="src/apps/keycloak/scripts/set-config.sh"

if [ ! -f "$TEMPLATE" ]; then
  fail "Missing realm template: $TEMPLATE"
fi

# The template names the realm and the domain by placeholder, substituted when
# the realm renders. This copy renders the local values so the contract below
# reads the realm the platform actually imports; placeholder checks read $TEMPLATE.
REALM="$(mktemp)"
trap 'rm -f "$REALM"' EXIT
jq --arg realm talos-cloud --arg domain talos-cloud.local \
  'walk(if type == "string" then gsub("__REALM__"; $realm) | gsub("__DOMAIN__"; $domain) else . end)' \
  "$TEMPLATE" > "$REALM"

echo "      - checking the realm is the single talos-cloud identity domain"
if [ "$(jq -r '.realm' "$REALM")" != "talos-cloud" ]; then
  fail "the realm must be named talos-cloud"
fi
if [ "$(jq -r '.enabled' "$REALM")" != "true" ]; then
  fail "the realm must be enabled"
fi
if [ "$(jq -r '.displayName' "$REALM")" != "Talos" ]; then
  fail "the realm's login wordmark must read Talos"
fi

echo "      - checking both platform groups exist"
for group in talos-cloud-admins talos-cloud-users; do
  if [ "$(jq -r --arg g "$group" '[.groups[] | select(.name == $g)] | length' "$REALM")" -ne 1 ]; then
    fail "the realm must declare the $group group exactly once"
  fi
done

echo "      - checking the admin user is a talos-cloud-admins member"
if [ "$(jq -r '.users | length' "$REALM")" -lt 1 ]; then
  fail "the realm must declare the admin user"
fi
if [ "$(jq -r '.users[0].groups | index("/talos-cloud-admins") // empty' "$REALM")" = "" ]; then
  fail "the admin user must be in /talos-cloud-admins"
fi

echo "      - checking the regular user is a talos-cloud-users member"
if [ "$(jq -r '.users[1].groups | index("/talos-cloud-users") // empty' "$REALM")" = "" ]; then
  fail "the regular user must be in /talos-cloud-users"
fi

echo "      - checking the forgejo client contract"
if [ "$(jq -r '[.clients[] | select(.clientId == "forgejo")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare the forgejo client"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "forgejo") | .publicClient' "$REALM")" != "false" ]; then
  fail "the forgejo client must be confidential"
fi
# The callback path carries the OIDC source's name, which is the organisation's,
# so the client allows the whole path rather than one provider name.
if [ "$(jq -r '.clients[] | select(.clientId == "forgejo") | .redirectUris | map(select(startswith("https://git.talos-cloud.local/user/oauth2/"))) | length' "$REALM")" -eq 0 ]; then
  fail "the forgejo redirect URI is missing"
fi
if [ "$(jq -r '[.clientScopes[]? | select(.name == "groups") | .protocolMappers[]? | select(.protocolMapper == "oidc-group-membership-mapper")] | length' "$REALM")" -ne 1 ]; then
  fail "the groups client scope must map group membership into its tokens"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "forgejo") | .attributes["pkce.code.challenge.method"]' "$REALM")" != "S256" ]; then
  fail "the forgejo client must require PKCE (S256)"
fi

echo "      - checking the nextcloud client contract"
if [ "$(jq -r '[.clients[] | select(.clientId == "nextcloud")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare the nextcloud client"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "nextcloud") | .publicClient' "$REALM")" != "false" ]; then
  fail "the nextcloud client must be confidential"
fi
# `user_oidc` returns to its own path, which answers with and without index.php
# because the image's rewrite rules accept both.
for path in /apps/user_oidc/code /index.php/apps/user_oidc/code; do
  if [ "$(jq -r --arg u "https://cloud.talos-cloud.local${path}" '.clients[] | select(.clientId == "nextcloud") | .redirectUris | index($u) // empty' "$REALM")" = "" ]; then
    fail "the nextcloud client must accept the user_oidc callback at ${path}"
  fi
done
if [ "$(jq -r '.clients[] | select(.clientId == "nextcloud") | .attributes["pkce.code.challenge.method"]' "$REALM")" != "S256" ]; then
  fail "the nextcloud client must require PKCE (S256)"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "nextcloud") | .secret' "$REALM")" != "__NEXTCLOUD_OIDC_CLIENT_SECRET__" ]; then
  fail "the nextcloud client secret must stay a placeholder in the committed template"
fi

echo "      - checking the CMS and the session service are declared here"
# `--import-realm` applies only to a realm that does not yet exist, so a client
# added by the seeder alone leaves a fresh import without a CMS or a session
# service. The realm file is the source of truth; the seeder reconciles above it.
for client in sites sites-sessions; do
  if [ "$(jq -r --arg c "$client" '[.clients[] | select(.clientId == $c)] | length' "$REALM")" -ne 1 ]; then
    fail "the realm must declare the $client client"
  fi
done
if [ "$(jq -r '.clients[] | select(.clientId == "sites") | .attributes["backchannel.logout.url"]' "$REALM")" != "https://talos-cloud.local/admin/auth/backchannel" ]; then
  fail "the sites client must declare its back-channel logout URL, or signing out elsewhere leaves the CMS session open"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "sites") | .attributes["backchannel.logout.session.required"]' "$REALM")" != "true" ]; then
  fail "the sites client must require a session id in the logout token"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "sites") | .redirectUris | map(select(endswith("/login/callback"))) | length' "$REALM")" -eq 0 ]; then
  fail "the sites client serves the portal's sign-in too, so it needs the portal callback"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "sites-sessions") | .serviceAccountsEnabled' "$REALM")" != "true" ]; then
  fail "the sessions client must be a service account: it is the only credential that can end a provider session"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "sites-sessions") | .standardFlowEnabled' "$REALM")" != "false" ]; then
  fail "the sessions client must not sign a person in"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "sites-sessions") | .directAccessGrantsEnabled' "$REALM")" != "true" ]; then
  fail "the sessions client must allow the password grant, or the account page cannot check a current password"
fi
# A placeholder the render substitutes is fine; a real secret in a committed file
# is not, and a client with no secret at all is how Keycloak is asked to mint one.
if [ "$(jq -r '[.clients[] | select(.clientId == "sites" or .clientId == "sites-sessions") | select(.secret != null)] | length' "$REALM")" -ne 0 ]; then
  fail "the committed realm must carry no secret for the CMS or session clients — Keycloak mints one at import"
fi
# The mapping the seeder used to make at runtime is now declared, or a fresh
# import yields a client whose admin calls answer 403.
if [ "$(jq -r '[.users[] | select(.serviceAccountClientId == "sites-sessions")
                       | .clientRoles["realm-management"] // [] | index("manage-users")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must grant the session service account manage-users, or a fresh import cannot administer"
fi
if [ "$(jq -r '[.clients[] | select(.clientId == "signup")] | length' "$REALM")" -ne 0 ]; then
  fail "there is no signup client: nothing creates one and nothing reads one"
fi

echo "      - checking the Inbuxa clients contract"
if [ "$(jq -r '.clients[] | select(.clientId == "oauth2-proxy") | .redirectUris | index("https://mail-admin.talos-cloud.local/oauth2/callback") // empty' "$REALM")" = "" ]; then
  fail "the oauth2-proxy client must accept the console's callback at mail-admin"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "oauth2-proxy") | .webOrigins | index("https://mail-admin.talos-cloud.local") // empty' "$REALM")" = "" ]; then
  fail "the oauth2-proxy client must allow the console origin"
fi
if [ "$(jq -r '[.clientScopes[]? | select(.name == "openid")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare the openid client scope so Inbuxa clients carry it by default"
fi
if [ "$(jq -r '[.clients[] | select(.clientId == "inbuxa-admin")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare the inbuxa-admin client"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-admin") | .publicClient' "$REALM")" != "true" ]; then
  fail "the inbuxa-admin client must be public"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-admin") | .standardFlowEnabled' "$REALM")" != "true" ]; then
  fail "the inbuxa-admin client must enable the authorization code flow"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-admin") | .directAccessGrantsEnabled' "$REALM")" != "false" ]; then
  fail "the inbuxa-admin client must not allow the password grant"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-admin") | .redirectUris | index("https://mail-admin.talos-cloud.local/oauth/callback") // empty' "$REALM")" = "" ]; then
  fail "the inbuxa-admin client must accept the console's callback"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-admin") | .webOrigins | index("https://mail-admin.talos-cloud.local") // empty' "$REALM")" = "" ]; then
  fail "the inbuxa-admin client must allow the console origin"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-admin") | .attributes["pkce.code.challenge.method"]' "$REALM")" != "S256" ]; then
  fail "the inbuxa-admin client must require PKCE (S256)"
fi
if ! jq -e '.clients[] | select(.clientId == "inbuxa-admin") | .attributes["post.logout.redirect.uris"] | contains("https://mail-admin.talos-cloud.local")' "$REALM" >/dev/null; then
  fail "the inbuxa-admin client must allow post-logout redirects to the console"
fi
for scope in profile email groups openid offline_access; do
  if [ "$(jq -r --arg n "$scope" '.clients[] | select(.clientId == "inbuxa-admin") | .defaultClientScopes | index($n) // empty' "$REALM")" = "" ]; then
    fail "the inbuxa-admin client must include the $scope scope by default"
  fi
done
if [ "$(jq -r '[.clients[] | select(.clientId == "inbuxa-admin") | .protocolMappers[]? | select(.protocolMapper == "oidc-audience-mapper" and .config["included.custom.audience"] == "inbuxa" and .config["access.token.claim"] == "true")] | length' "$REALM")" -ne 1 ]; then
  fail "the inbuxa-admin client must add the inbuxa audience to access tokens"
fi
if [ "$(jq -r '[.clients[] | select(.clientId == "inbuxa-seeder")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare the inbuxa-seeder client"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-seeder") | .publicClient' "$REALM")" != "false" ]; then
  fail "the inbuxa-seeder client must be confidential"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-seeder") | .serviceAccountsEnabled' "$REALM")" != "true" ]; then
  fail "the inbuxa-seeder client must be a service account"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-seeder") | .standardFlowEnabled' "$REALM")" != "false" ]; then
  fail "the inbuxa-seeder client must not sign a person in"
fi
if [ "$(jq -r '.clients[] | select(.clientId == "inbuxa-seeder") | .directAccessGrantsEnabled' "$REALM")" != "false" ]; then
  fail "the inbuxa-seeder client must not allow the password grant"
fi
for scope in openid email; do
  if [ "$(jq -r --arg n "$scope" '.clients[] | select(.clientId == "inbuxa-seeder") | .defaultClientScopes | index($n) // empty' "$REALM")" = "" ]; then
    fail "the inbuxa-seeder client must include the $scope scope by default"
  fi
done
if [ "$(jq -r '[.clients[] | select(.clientId == "inbuxa-seeder") | .protocolMappers[]? | select(.protocolMapper == "oidc-audience-mapper" and .config["included.custom.audience"] == "inbuxa" and .config["access.token.claim"] == "true")] | length' "$REALM")" -ne 1 ]; then
  fail "the inbuxa-seeder client must add the inbuxa audience to access tokens"
fi
if [ "$(jq -r '[.clients[] | select(.clientId == "inbuxa-seeder") | select(.secret != null)] | length' "$REALM")" -ne 0 ]; then
  fail "the committed realm must carry no secret for the Inbuxa seeder — Keycloak mints one at import"
fi

echo "      - checking the groups client scope is declared and requested"
if [ "$(jq -r '[.clientScopes[]? | select(.name == "groups")] | length' "$REALM")" -ne 1 ]; then
  fail "the realm must declare a groups client scope"
fi
if [ "$(jq -r '[.clientScopes[] | select(.name == "groups") | .protocolMappers[] | select(.protocolMapper == "oidc-group-membership-mapper")] | length' "$REALM")" -ne 1 ]; then
  fail "the groups client scope must carry the group membership mapper"
fi
for required in profile email groups; do
  if [ "$(jq -r --arg n "$required" '[.clientScopes[]? | select(.name == $n)] | length' "$REALM")" -ne 1 ]; then
    fail "the realm must declare the $required client scope"
  fi
  if [ "$(jq -r --arg n "$required" '.clients[] | select(.clientId == "forgejo") | .defaultClientScopes | index($n) // empty' "$REALM")" = "" ]; then
    fail "the forgejo client must include the $required scope by default"
  fi
  if [ "$(jq -r --arg n "$required" '.clients[] | select(.clientId == "nextcloud") | .defaultClientScopes | index($n) // empty' "$REALM")" = "" ]; then
    fail "the nextcloud client must include the $required scope by default"
  fi
done

echo "      - checking no secret is committed in the template"
if ! grep -Fq '__FORGEJO_OIDC_CLIENT_SECRET__' "$TEMPLATE"; then
  fail "the client secret must stay a placeholder in the committed template"
fi
if ! grep -Fq '__ADMIN_PASSWORD__' "$TEMPLATE"; then
  fail "the admin password must stay a placeholder in the committed template"
fi

echo "      - checking the render injects every placeholder"
for token in __ADMIN_USERNAME__ __ADMIN_EMAIL__ __ADMIN_PASSWORD__ __FORGEJO_OIDC_CLIENT_SECRET__ __NEXTCLOUD_OIDC_CLIENT_SECRET__
do
  if ! grep -Fq "$token" "$TEMPLATE"; then
    fail "the template is missing the $token placeholder"
  fi
done
for arg in realm domain admin_username admin_password admin_email forgejo_secret nextcloud_secret; do
  if ! grep -Fq -- "--arg $arg" "$RENDER"; then
    fail "render-realm.sh must pass --arg $arg to jq"
  fi
done
if ! grep -Fq "render-realm.sh" "$CONFIG"; then
  fail "set-config.sh must render through render-realm.sh"
fi

echo "      - checking a second factor is available, never demanded"
# The realm sets no default required action, so a member who has not enrolled
# still signs in; enrolment is armed per person from /account.
if [ "$(jq -r '.defaultRequiredActions // [] | length' "$REALM")" -ne 0 ]; then
  fail "the realm must not require an action of everyone: a member who never enrolled still signs in"
fi
if [ "$(jq -r '.ssoSessionIdleTimeout' "$REALM")" != "1800" ]; then
  fail "the idle timeout must be stated, not inherited: the proxy cookie is sized against it"
fi

echo "      - checking the committed template carries no environment-specific attribute"
# A committed transport would point a deployment at a host it does not have.
for attribute in smtpServer resetPasswordAllowed passwordPolicy bruteForceProtected; do
  if [ "$(jq -r --arg a "$attribute" 'has($a)' "$REALM")" != "false" ]; then
    fail "the template must not carry $attribute; it is decided per environment"
  fi
done

echo "      - checking the rendered realm for each environment"
# Self-contained: the dummy values here override anything .env provides.
render_for() { # <env> <out>
  env \
    TALOS_CLOUD_ENV="$1" \
    KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=admin \
    KEYCLOAK_ADMIN_EMAIL=admin@talos-cloud.local \
    KEYCLOAK_REALM_ADMIN_USERNAME=talos-cloud-admin KEYCLOAK_REALM_ADMIN_PASSWORD=realm-secret \
    KEYCLOAK_REALM_ADMIN_EMAIL=talos-cloud-admin@talos-cloud.local \
    KEYCLOAK_USER_USERNAME=user1 KEYCLOAK_USER_PASSWORD=user-secret \
    KEYCLOAK_USER_EMAIL=user1@talos-cloud.local \
    KEYCLOAK_USER2_USERNAME=user2 KEYCLOAK_USER2_PASSWORD=user2-secret \
    KEYCLOAK_USER2_EMAIL=user2@talos-cloud.local \
    FORGEJO_OIDC_CLIENT_SECRET=forgejo-secret \
    OAUTH2_PROXY_CLIENT_SECRET=oauth2-secret \
    NEXTCLOUD_OIDC_CLIENT_SECRET=nextcloud-secret \
    ARGOCD_OIDC_CLIENT_SECRET=argocd-secret \
    "$RENDER" "$2"
}

local_realm="$(mktemp)"
demo_realm="$(mktemp)"
staging_realm="$(mktemp)"
prod_realm="$(mktemp)"
trap 'rm -f "$REALM" "$local_realm" "$demo_realm" "$staging_realm" "$prod_realm"' EXIT

render_for local "$local_realm" || fail "the realm does not render for local"
render_for demo "$demo_realm" || fail "the realm does not render for demo"
render_for staging "$staging_realm" || fail "the realm does not render for staging"
render_for prod "$prod_realm" || fail "the realm does not render for prod"

# Dev has a mail transport (smtp4dev), so the reset link is offered and points at it.
if [ "$(jq -r '.resetPasswordAllowed' "$local_realm")" != "true" ]; then
  fail "the local cluster must offer the password reset: it has a transport"
fi
if [ "$(jq -r '.smtpServer.host' "$local_realm")" != "smtp4dev" ]; then
  fail "the local realm must send through smtp4dev"
fi
if [ "$(jq -r '.smtpServer.port' "$local_realm")" != "1025" ]; then
  fail "the local realm must send through the smtp4dev SMTP port"
fi
# Dev passwords are the account's own username, so no policy may apply.
if [ "$(jq -r 'has("passwordPolicy")' "$local_realm")" != "false" ]; then
  fail "the local realm must carry no policy; its passwords are the usernames"
fi
if [ "$(jq -r '.users[0].credentials[0].value' "$local_realm")" != "talos-cloud-admin" ]; then
  fail "the local realm must keep the password-is-the-username rule"
fi

# The demo is ephemeral and public: its declared passwords are the usernames,
# so no policy may apply there either.
if [ "$(jq -r 'has("passwordPolicy")' "$demo_realm")" != "false" ]; then
  fail "the demo realm must carry no policy; its passwords are the usernames"
fi
if [ "$(jq -r '.users[1].credentials[0].value' "$demo_realm")" != "user1" ]; then
  fail "the demo realm must seed the member password as its username"
fi
# A demo operator leaves the .env realm passwords at their template values:
# they are not injected, so the render must not refuse them.
if ! env \
  TALOS_CLOUD_ENV=demo \
  KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=CHANGE_ME_ADMIN \
  KEYCLOAK_ADMIN_EMAIL=admin@talos-cloud.local \
  KEYCLOAK_REALM_ADMIN_USERNAME=talos-cloud-admin \
  KEYCLOAK_REALM_ADMIN_PASSWORD=CHANGE_ME_REALM_ADMIN \
  KEYCLOAK_REALM_ADMIN_EMAIL=talos-cloud-admin@talos-cloud.local \
  KEYCLOAK_USER_USERNAME=user1 KEYCLOAK_USER_PASSWORD=CHANGE_ME_USER \
  KEYCLOAK_USER_EMAIL=user1@talos-cloud.local \
  KEYCLOAK_USER2_USERNAME=user2 KEYCLOAK_USER2_PASSWORD=CHANGE_ME_USER2 \
  KEYCLOAK_USER2_EMAIL=user2@talos-cloud.local \
  FORGEJO_OIDC_CLIENT_SECRET=forgejo-secret \
  OAUTH2_PROXY_CLIENT_SECRET=oauth2-secret \
  NEXTCLOUD_OIDC_CLIENT_SECRET=nextcloud-secret \
  ARGOCD_OIDC_CLIENT_SECRET=argocd-secret \
  "$RENDER" "$demo_realm" >/dev/null 2>&1; then
  fail "the demo render must not gate the .env passwords it does not inject"
fi

# The realm declares one administrator; `admin` is the master realm's and is not a
# user here. What matters is that the realm's administrator takes the *realm*
# administrator's address, not the master administrator's.
if [ "$(jq -r '.users[0].email' "$local_realm")" != "talos-cloud-admin@talos-cloud.local" ]; then
  fail "the platform administrator must take KEYCLOAK_REALM_ADMIN_EMAIL, not the master administrator's address"
fi
if [ "$(jq -r '[.users[] | select(.email == "admin@talos-cloud.local")] | length' "$local_realm")" -ne 0 ]; then
  fail "no realm user may carry the master administrator's address"
fi
# The two addresses live in different realms, so only .env.dist can keep them
# apart — and it is the file a new checkout copies.
if [ "$(grep -E '^KEYCLOAK_ADMIN_EMAIL=' .env.dist | cut -d= -f2)" = \
     "$(grep -E '^KEYCLOAK_REALM_ADMIN_EMAIL=' .env.dist | cut -d= -f2)" ]; then
  fail ".env.dist must not give the master administrator and the platform administrator one address"
fi

# Production and staging run Inbuxa, so the reset link is offered and the realm
# submits through its mail host as the no-reply sender, with TLS and auth.
for env_realm in "$prod_realm" "$staging_realm"; do
  if [ "$(jq -r '.resetPasswordAllowed' "$env_realm")" != "true" ]; then
    fail "staging and prod must offer the password reset: Inbuxa is their transport"
  fi
  if [ "$(jq -r '.smtpServer.host' "$env_realm")" != "mail.talos-cloud.local" ]; then
    fail "staging and prod must send through Inbuxa's mail host"
  fi
  if [ "$(jq -r '.smtpServer.port' "$env_realm")" != "465" ] ||
    [ "$(jq -r '.smtpServer.ssl' "$env_realm")" != "true" ] ||
    [ "$(jq -r '.smtpServer.starttls' "$env_realm")" != "false" ] ||
    [ "$(jq -r '.smtpServer.auth' "$env_realm")" != "true" ]; then
    fail "staging and prod must submit over implicit TLS on 465 with authentication"
  fi
  if [ "$(jq -r '.smtpServer.user' "$env_realm")" != "no-reply@talos-cloud.local" ]; then
    fail "the realm's mail transport must use the no-reply sender's address"
  fi
  if [ "$(jq -r '.smtpServer.password // ""' "$env_realm")" != "" ]; then
    fail "the realm template must not embed an operator sender password; the seeder reconciles its app password"
  fi
done
if grep -Fq 'INBUXA_SMTP_PASSWORD' src/apps/keycloak/scripts/realm-attributes.sh; then
  fail "the realm attributes must not read the retired sender password"
fi
grep -Fq 'keycloak_reconcile_smtp_password' src/scripts/seed-platform.sh &&
  grep -Fq 'smtpServer' src/scripts/seed-platform.sh ||
  fail "the seeder must reconcile the realm's smtpServer password through the Admin API"
if [ "$(jq -r '.passwordPolicy' "$prod_realm")" != "length(12) and notUsername and notEmail" ]; then
  fail "prod must carry the password policy"
fi
if [ "$(jq -r '.users[0].credentials[0].value' "$prod_realm")" != "realm-secret" ]; then
  fail "outside local the realm must take the passwords from the environment"
fi
if [ "$(jq -r '.passwordPolicy' "$staging_realm")" != "length(12) and notUsername and notEmail" ]; then
  fail "staging must carry the password policy, unlike dev"
fi
# The demo runs no mail server, so it keeps the cleared transport and no reset link.
if [ "$(jq -r '.resetPasswordAllowed' "$demo_realm")" != "false" ] ||
  [ "$(jq -r '.smtpServer | length' "$demo_realm")" != "0" ]; then
  fail "the demo must carry no mail transport and no reset link"
fi

# Throttling is not environment-dependent: guessing is throttled everywhere.
for realm in "$local_realm" "$staging_realm" "$prod_realm"; do
  if [ "$(jq -r '.bruteForceProtected' "$realm")" != "true" ]; then
    fail "brute-force protection must be on in every environment"
  fi
done

echo "      - checking the realm policy matches the password the portal offers"
# A realm floor above the portal's leaves a sign-up it accepted impossible to
# reconcile; below it, the hardening is decorative. One number, two files.
portal_min="$(sed -n 's/^const PASSWORD_MIN = \([0-9][0-9]*\);/\1/p' src/apps/sites/signup.js)"
[ -n "$portal_min" ] || fail "signup.js must declare PASSWORD_MIN"
realm_min="$(jq -r '.passwordPolicy' "$prod_realm" | sed -n 's/^length(\([0-9][0-9]*\)).*/\1/p')"
[ -n "$realm_min" ] || fail "the realm policy must declare a length()"
if [ "$portal_min" != "$realm_min" ]; then
  fail "the portal offers $portal_min characters while the realm demands $realm_min"
fi

echo "      - checking an existing realm is updated through the admin API"
# The realm import only runs for a realm that does not exist yet, so bootstrap.sh
# has to write the same attributes or a live cluster never sees them.
for attribute in bruteForceProtected resetPasswordAllowed passwordPolicy smtpServer displayName; do
  if ! grep -Fq -- "-s $attribute=" src/apps/keycloak/scripts/bootstrap.sh; then
    fail "bootstrap.sh must set $attribute on the existing realm"
  fi
done
if ! grep -Fq "realm-attributes.sh" src/apps/keycloak/scripts/bootstrap.sh; then
  fail "bootstrap.sh must take the attributes from realm-attributes.sh"
fi
# Naming the flags is not the same as handing over the values: a -s with an empty
# operand is silently accepted and changes nothing.
if ! grep -Fq 'bash "$REALM_BRUTE_FORCE" "$REALM_RESET_PASSWORD" "$REALM_PASSWORD_POLICY" "$REALM_SMTP_JSON" "$REALM_SMTP_UPDATE"' src/apps/keycloak/scripts/bootstrap.sh; then
  fail "bootstrap.sh must pass the values into the pod, not only name the flags"
fi
if ! grep -Fq 'if [ "$5" = yes ]; then' src/apps/keycloak/scripts/bootstrap.sh ||
  ! grep -Fq 'REALM_SMTP_UPDATE="no"' src/apps/keycloak/scripts/realm-attributes.sh; then
  fail "bootstrap must leave smtpServer to the seeder where Inbuxa runs"
fi
# The password grant verifies a member's current password; the direct grant
# flow's conditional OTP step would refuse a correct password for TOTP users.
if ! grep -Fq 'authentication/flows/direct%20grant/executions' src/apps/keycloak/scripts/bootstrap.sh; then
  fail "bootstrap.sh must disable the direct-grant OTP step on an existing realm"
fi
# kcadm defaults to the master realm; the flow to change is the talos-cloud one.
if ! grep -Fq 'authentication/flows/direct%20grant/executions" -r "$THEME"' src/apps/keycloak/scripts/bootstrap.sh; then
  fail "the direct-grant flow update must name the talos-cloud realm"
fi
# Without the OTP step, any other client holding the grant would skip the second
# factor; only the confidential session client may keep it.
if ! grep -Fq 'directAccessGrantsEnabled=false' src/apps/keycloak/scripts/bootstrap.sh; then
  fail "bootstrap.sh must revoke the direct grant from clients other than sites-sessions"
fi
if grep -Eq '\|[[:space:]]*head([[:space:]]|$)' src/apps/keycloak/scripts/bootstrap.sh; then
  fail "bootstrap.sh must not pipe into head under pipefail"
fi

echo "    - keycloak realm template is valid"
