#!/usr/bin/env bash
# Inbuxa's Keycloak OIDC directory, the seeder's service-token sign-in and the
# talos-cloud-admins -> Inbuxa Admin role mapping, all behind the operator
# switch and safe to roll back to the internal directory.

set -euo pipefail

fail() {
  echo "INBUXA OIDC DIRECTORY TEST FAILED: $1" >&2
  exit 1
}

SEED="src/scripts/seed-platform.sh"
SEED_JSON="gitops/remote-template/manifests/talos-cloud/inbuxa/seed.json"
SECRETS="src/apps/seeder/scripts/set-secrets.sh"
[ -f "$SEED" ] || fail "missing $SEED"
[ -f "$SEED_JSON" ] || fail "missing $SEED_JSON"

echo "    - validating Inbuxa OIDC directory and admin role reconciliation"

extract_fn() { # <name>
  awk -v n="$1" '
    $0 ~ "^" n "\\(\\) \\{" {flag=1}
    flag {print}
    flag && /^}/ {exit}
  ' "$SEED"
}

load_helpers() { # <name...>
  local name helpers=""
  for name in "$@"; do
    grep -Fq "${name}()" "$SEED" || fail "the seeder must define ${name}"
    helpers+=$'\n'"$(extract_fn "$name")"
  done
  eval "$helpers"
}

echo "      - checking the seed creates the directory and seeder account, internal by default"
jq -e '
  .methodCalls[2][1].create.d
  | (.directoryId // null) == null
' "$SEED_JSON" >/dev/null ||
  fail "a new store must keep the internal directory (default off): domain.directoryId unset/null"
jq -e '
  [.methodCalls[] | select(.[0] == "x:Directory/set") | .[1].create.keycloak] as $dirs
  | ($dirs | length) == 1
  and ($dirs[0]."@type" == "Oidc")
  and (($dirs[0].description // "") | length > 0)
  and ($dirs[0].issuerUrl == "https://auth.demo.talos-cloud.eu/realms/talos-cloud")
  and ($dirs[0].requireAudience == "inbuxa")
  and ($dirs[0].requireScopes == {"openid": true, "email": true})
  and ($dirs[0].claimUsername == "preferred_username")
  and ($dirs[0].usernameDomain == "demo.talos-cloud.eu")
  and ($dirs[0].claimName == "name")
  and ($dirs[0].claimGroups == "groups")
' "$SEED_JSON" >/dev/null ||
  fail "seed.json must create the Keycloak Oidc directory with the required claims and audience"
jq -e '
  .methodCalls[6][1].create.seeder
  | ."@type" == "User"
  and .name == "service-account-inbuxa-seeder"
  and .domainId == "#d"
  and .roles."@type" == "Admin"
  and ((.credentials // {}) | length) == 0
  and ((.credentials // {}) | to_entries | any(.value."@type" == "Password")) == false
' "$SEED_JSON" >/dev/null ||
  fail "seed.json must pre-create the seeder service-account mailbox with Admin and no password"
for env in staging prod; do
  domain="$(bash src/scripts/env-domain.sh "$env")"
  rendered="gitops/$env/manifests/talos-cloud/inbuxa/seed.json"
  [ -f "$rendered" ] || fail "missing rendered seed for $env"
  jq -e --arg domain "$domain" '
    [.methodCalls[] | select(.[0] == "x:Directory/set") | .[1].create.keycloak][0]
    | .issuerUrl == "https://auth.\($domain)/realms/talos-cloud"
      and .usernameDomain == $domain
  ' "$rendered" >/dev/null ||
    fail "$env's rendered seed must name its own Keycloak issuer and username domain"
done

echo "      - checking the seeder client token carries the domain address claim"
seeder_client="$(jq -c '.clients[] | select(.clientId == "inbuxa-seeder")' src/apps/keycloak/config/realm.json)"
jq -e '
  (.defaultClientScopes | index("profile")) != null
  and ([.protocolMappers[]? | select(.protocolMapper == "oidc-hardcoded-claim-mapper"
      and .config["claim.name"] == "upn"
      and .config["claim.value"] == "service-account-inbuxa-seeder@__DOMAIN__"
      and .config["access.token.claim"] == "true")] | length) == 1
' <<<"$seeder_client" >/dev/null ||
  fail "the realm's inbuxa-seeder client must emit preferred_username and the domain upn claim"
seed_seeder_block="$(awk '/seeder_body=/{found=1} found{print} found && /\}.*\)"/{exit}' "$SEED")"
grep -Fq 'defaultClientScopes: ["openid", "email", "profile"]' <<<"$seed_seeder_block" ||
  fail "the seed reconciliation must attach profile to inbuxa-seeder"
grep -Fq 'oidc-hardcoded-claim-mapper' <<<"$seed_seeder_block" &&
  grep -Fq '"claim.value": "service-account-inbuxa-seeder@\($domain)"' <<<"$seed_seeder_block" ||
  fail "the seed reconciliation must give inbuxa-seeder the domain address claim Inbuxa needs to pick the directory"
grep -Fq 'keycloak_attach_default_scopes "${seeder_id}" openid email profile' "$SEED" ||
  fail "the seed must attach the profile scope to an existing inbuxa-seeder client"

echo "      - checking the directory payload and reconcile"
LOADED="$(extract_fn inbuxa_directory_payload)"
LOADED+=$'\n'"$(extract_fn inbuxa_directory_sso_enabled)"
LOADED+=$'\n'"$(extract_fn inbuxa_directory_json)"
LOADED+=$'\n'"$(extract_fn inbuxa_reconcile_directory)"
LOADED+=$'\n'"$(extract_fn inbuxa_domain_directory_id)"
LOADED+=$'\n'"$(extract_fn inbuxa_authentication_directory_id)"
LOADED+=$'\n'"$(extract_fn inbuxa_reconcile_default_directory)"
LOADED+=$'\n'"$(extract_fn inbuxa_reconcile_domain_directory)"
LOADED+=$'\n'"$(extract_fn inbuxa_response_ok)"
eval "$LOADED"
ISSUER="https://auth.demo.talos-cloud.eu/realms/talos-cloud"
TALOS_CLOUD_DOMAIN="demo.talos-cloud.eu"
payload="$(inbuxa_directory_payload)"
jq -e '
  ."@type" == "Oidc" and (.description | length > 0)
  and .issuerUrl == "https://auth.demo.talos-cloud.eu/realms/talos-cloud"
  and .requireAudience == "inbuxa"
  and .requireScopes == {"openid": true, "email": true}
  and .claimUsername == "preferred_username" and .usernameDomain == "demo.talos-cloud.eu"
  and .claimName == "name" and .claimGroups == "groups"
' <<<"$payload" >/dev/null ||
  fail "the directory payload must carry the Keycloak OIDC settings"

jmap_log="$(mktemp)"
trap 'rm -f "$jmap_log"' EXIT
inbuxa_jmap() { # <calls>
  local calls="$1" method
  printf '%s\n' "$calls" >> "$jmap_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Directory/get)
      jq -e '.[0][1].ids == null' <<<"$calls" >/dev/null ||
        fail "the directory lookup must list x:Directory/get with ids null"
      jq -nc '[["x:Directory/get", {list: []}, "dg"]]'
      ;;
    x:Directory/set)
      if jq -e '.[0][1].create.keycloak' <<<"$calls" >/dev/null 2>&1; then
        jq -e '
          .[0][1].create.keycloak
          | ."@type" == "Oidc" and .requireAudience == "inbuxa"
            and .requireScopes == {"openid": true, "email": true}
            and .issuerUrl == "https://auth.demo.talos-cloud.eu/realms/talos-cloud"
        ' <<<"$calls" >/dev/null || fail "the directory create must carry the OIDC payload"
        jq -nc '[["x:Directory/set", {created: {keycloak: {id: "dir-1"}}}, "dc"]]'
      else
        jq -e '.[0][1].update["dir-1"] | ."@type" == null and .claimUsername == "preferred_username"' \
          <<<"$calls" >/dev/null || fail "the directory update must patch the flattened properties"
        jq -nc '[["x:Directory/set", {updated: {"dir-1": null}}, "du"]]'
      fi
      ;;
    *) return 1 ;;
  esac
}
dir_id="$(inbuxa_reconcile_directory)" || fail "creating the missing OIDC directory must succeed"
[ "$dir_id" = "dir-1" ] || fail "directory reconcile must return the created id"
grep -Fq '"x:Directory/get"' "$jmap_log" || fail "directory reconcile must list directories"
: > "$jmap_log"
inbuxa_jmap() {
  local calls="$1" method
  printf '%s\n' "$calls" >> "$jmap_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Directory/get)
      jq -nc --argjson payload "$payload" '
        [["x:Directory/get", {list: [($payload + {id: "dir-1"})]}, "dg"]]'
      ;;
    *) return 1 ;;
  esac
}
: > "$jmap_log"
dir_id="$(inbuxa_reconcile_directory)" || fail "an already-converged directory must reconcile"
[ "$dir_id" = "dir-1" ] || fail "existing matching directory must keep its id"
if grep -Fq '"x:Directory/set"' "$jmap_log"; then
  fail "an already-converged directory must not be rewritten (avoids a reload every minute)"
fi

inbuxa_jmap() { # matching existing directory with a stale claim
  local calls="$1" method
  printf '%s\n' "$calls" >> "$jmap_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Directory/get)
      jq -nc '[["x:Directory/get", {list: [{
        "@type": "Oidc", id: "dir-1", description: "Talos Cloud Keycloak",
        issuerUrl: "https://auth.demo.talos-cloud.eu/realms/talos-cloud",
        requireAudience: "inbuxa", requireScopes: {openid: true, email: true},
        claimUsername: "preferred_username", usernameDomain: "demo.talos-cloud.eu",
        claimName: "name", claimGroups: "old-groups"
      }]}, "dg"]]'
      ;;
    x:Directory/set)
      jq -nc '[["x:Directory/set", {updated: {"dir-1": null}}, "du"]]'
      ;;
    *) return 1 ;;
  esac
}
: > "$jmap_log"
dir_id="$(inbuxa_reconcile_directory)" || fail "a drifting directory must update"
[ "$dir_id" = "dir-1" ] || fail "updated directory must keep its id"
grep -Fq '"claimGroups":"groups"' "$jmap_log" ||
  fail "a drifting directory must be patched to the desired claims"

echo "      - checking the operator flag and rollback"
INBUXA_DIRECTORY_SSO=""
inbuxa_directory_sso_enabled && fail "the directory switch must be off by default"
for value in 1 true yes on; do
  INBUXA_DIRECTORY_SSO="$value"
  inbuxa_directory_sso_enabled || fail "INBUXA_DIRECTORY_SSO=$value must turn the switch on"
done
for value in 0 false no off; do
  INBUXA_DIRECTORY_SSO="$value"
  if inbuxa_directory_sso_enabled; then
    fail "INBUXA_DIRECTORY_SSO=$value must leave the switch off"
  fi
done

: > "$jmap_log"
inbuxa_jmap() { # current state comes from CURRENT_DIR/CURRENT_AUTH_DIR; sets recorded
  local calls="$1" method
  printf '%s\n' "$calls" >> "$jmap_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Domain/get)
      jq -nc --arg dir "${CURRENT_DIR:-}" '[["x:Domain/get", {list: [{
        id: "dom-1", name: "demo.talos-cloud.eu",
        directoryId: (if $dir == "" then null else $dir end)
      }]}, "dg"]]'
      ;;
    x:Domain/set)
      jq -nc '[["x:Domain/set", {updated: {"dom-1": null}}, "ds"]]'
      ;;
    x:Authentication/get)
      jq -e '.[0][1].ids == ["singleton"]' <<<"$calls" >/dev/null ||
        fail "the server-default lookup must read the singleton id"
      jq -nc --arg dir "${CURRENT_AUTH_DIR:-}" '[["x:Authentication/get", {list: [{
        id: "singleton",
        directoryId: (if $dir == "" then null else $dir end)
      }]}, "ag"]]'
      ;;
    x:Authentication/set)
      jq -e '.[0][1].update | (keys == ["singleton"]) and (.singleton | keys == ["directoryId"])' \
        <<<"$calls" >/dev/null ||
        fail "the server-default update must target the singleton's directoryId"
      jq -nc '[["x:Authentication/set", {updated: {"singleton": null}}, "as"]]'
      ;;
    *) return 1 ;;
  esac
}
CURRENT_DIR="" CURRENT_AUTH_DIR="" INBUXA_DIRECTORY_SSO="0"
inbuxa_reconcile_domain_directory "dom-1" "dir-1" ||
  fail "flag off on an internal domain must be a no-op"
if grep -Fq '"x:Domain/set"' "$jmap_log" || grep -Fq '"x:Authentication/set"' "$jmap_log"; then
  fail "flag off must not write when the domain and default are already internal"
fi

: > "$jmap_log"
CURRENT_DIR="dir-1" CURRENT_AUTH_DIR="dir-1" INBUXA_DIRECTORY_SSO="0"
inbuxa_reconcile_domain_directory "dom-1" "dir-1" ||
  fail "turning the flag off must roll back to the internal directory"
grep -Eq '"x:Domain/set".*"directoryId":null' "$jmap_log" ||
  fail "rollback must set the domain directoryId to null (internal)"
auth_set="$(grep -F '"x:Authentication/set"' "$jmap_log" | tail -n1)"
jq -e '.[0][1].update.singleton.directoryId == null' <<<"${auth_set:-null}" >/dev/null ||
  fail "rollback must clear the server-default directory"

: > "$jmap_log"
CURRENT_DIR="" CURRENT_AUTH_DIR="" INBUXA_DIRECTORY_SSO="1"
inbuxa_reconcile_domain_directory "dom-1" "dir-1" ||
  fail "turning the flag on must point the domain at the OIDC directory"
grep -Eq '"x:Domain/set".*"directoryId":"dir-1"' "$jmap_log" ||
  fail "flag on must set the domain directoryId to the directory id"
auth_set="$(grep -F '"x:Authentication/set"' "$jmap_log" | tail -n1)"
jq -e '.[0][1].update.singleton.directoryId == "dir-1"' <<<"${auth_set:-null}" >/dev/null ||
  fail "flag on must point the server-default directory at the OIDC directory too"

: > "$jmap_log"
CURRENT_DIR="dir-1" CURRENT_AUTH_DIR="dir-1" INBUXA_DIRECTORY_SSO="1"
inbuxa_reconcile_domain_directory "dom-1" "dir-1" ||
  fail "an already-switched domain must reconcile idempotently"
if grep -Fq '"x:Domain/set"' "$jmap_log" || grep -Fq '"x:Authentication/set"' "$jmap_log"; then
  fail "flag on must not rewrite a domain already pointing at the directory"
fi

: > "$jmap_log"
CURRENT_DIR="dir-1" CURRENT_AUTH_DIR="" INBUXA_DIRECTORY_SSO="1"
inbuxa_reconcile_domain_directory "dom-1" "dir-1" ||
  fail "a missing server-default directory must be reconciled on its own"
auth_set="$(grep -F '"x:Authentication/set"' "$jmap_log" | tail -n1)"
jq -e '.[0][1].update.singleton.directoryId == "dir-1"' <<<"${auth_set:-null}" >/dev/null ||
  fail "the default directory must be set even when the domain already matches"
if grep -Fq '"x:Domain/set"' "$jmap_log"; then
  fail "an already-switched domain must not be rewritten while reconciling the default"
fi

echo "      - checking the Inbuxa lookups keep the first match on a large answer"
pad="$(printf '%0120d' 0 | tr '0' 'x')"
inbuxa_jmap() {
  local calls="$1" method
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Domain/get)
      jq -nc '[["x:Domain/get", {list: [range(4000) | {id: "dom-1", directoryId: ("dir-" + ("x" * 120) + "-" + tostring)}]}, "dg"]]'
      ;;
    x:Authentication/get)
      jq -nc '[["x:Authentication/get", {list: [range(4000) | {id: "singleton", directoryId: ("dir-" + ("x" * 120) + "-" + tostring)}]}, "ag"]]'
      ;;
    x:Directory/get)
      jq -nc --arg issuer "${ISSUER}" '[["x:Directory/get", {list: [range(4000) | {
        "@type": "Oidc", id: ("dir-" + ("x" * 120) + "-" + tostring),
        issuerUrl: $issuer, description: "Talos Cloud Keycloak"
      }]}, "dg"]]'
      ;;
    *) return 1 ;;
  esac
}
expected_dir="dir-${pad}-0"
got="$(inbuxa_domain_directory_id "dom-1")" ||
  fail "a large domain list must not fail the directory lookup"
[ "$got" = "$expected_dir" ] ||
  fail "the first matching domain's directory must win (got: $got)"
got="$(inbuxa_authentication_directory_id)" ||
  fail "a large authentication list must not fail the default-directory lookup"
[ "$got" = "$expected_dir" ] ||
  fail "the first matching server-default directory must win (got: $got)"
got="$(inbuxa_directory_json)" ||
  fail "a large directory list must not fail the OIDC directory lookup"
[ "$(jq -r '.id' <<<"${got:-null}")" = "$expected_dir" ] ||
  fail "the first matching OIDC directory must win (got: $got)"

inbuxa_jmap() {
  local calls="$1" method
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Domain/get | x:Authentication/get | x:Directory/get)
      jq -nc --arg m "$method" '[[$m, {list: []}, "dg"]]'
      ;;
    *) return 1 ;;
  esac
}
[ -z "$(inbuxa_domain_directory_id "dom-1")" ] ||
  fail "an empty domain list must read as no directory"
[ -z "$(inbuxa_authentication_directory_id)" ] ||
  fail "an empty authentication list must read as no default directory"
[ -z "$(inbuxa_directory_json)" ] ||
  fail "an empty directory list must read as no OIDC directory"

if grep -Eq '\|[[:space:]]*head([[:space:]]|$)' "$SEED"; then
  fail "the seeder must not pipe into head under pipefail"
fi

echo "      - checking the Inbuxa lookups treat a missing or null id as absent"
LOADED="$(extract_fn inbuxa_domain_id)"
LOADED+=$'\n'"$(extract_fn inbuxa_allowed_ip_id)"
LOADED+=$'\n'"$(extract_fn inbuxa_response_ok)"
eval "$LOADED"
TALOS_CLOUD_DOMAIN="demo.talos-cloud.eu"
inbuxa_jmap() {
  local calls="$1" method
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Domain/query)
      jq -nc --argjson list "${DOMAIN_LIST:-[]}" '[
        ["x:Domain/query", {filter: {name: "demo.talos-cloud.eu"}}, "dq"],
        ["x:Domain/get", {list: $list}, "dg"]]'
      ;;
    x:AllowedIp/query)
      jq -nc --argjson list "${IP_LIST:-[]}" '[
        ["x:AllowedIp/query", {filter: {address: "10.42.0.0/16"}}, "aq"],
        ["x:AllowedIp/get", {list: $list}, "ag"]]'
      ;;
    *) return 1 ;;
  esac
}
DOMAIN_LIST='[{"name":"demo.talos-cloud.eu","id":"dom-1"}]'
[ "$(inbuxa_domain_id)" = "dom-1" ] || fail "the domain lookup must return the matching domain's id"
DOMAIN_LIST='[{"name":"demo.talos-cloud.eu","id":null},{"name":"other.talos-cloud.eu","id":"dom-2"}]'
[ -z "$(inbuxa_domain_id)" ] || fail "a null domain id must read as absent, not \"null\""
DOMAIN_LIST='[]'
[ -z "$(inbuxa_domain_id)" ] || fail "an empty domain list must read as no domain"
IP_LIST='[{"address":"10.42.0.0/16","id":"ip-1"}]'
[ "$(inbuxa_allowed_ip_id "10.42.0.0/16")" = "ip-1" ] ||
  fail "the allowed-ip lookup must return the matching id"
IP_LIST='[{"address":"10.42.0.0/16","id":null}]'
[ -z "$(inbuxa_allowed_ip_id "10.42.0.0/16")" ] ||
  fail "a null allowed-ip id must read as absent, not \"null\""
IP_LIST='[]'
[ -z "$(inbuxa_allowed_ip_id "10.42.0.0/16")" ] ||
  fail "an empty allowed-ip list must read as no id"

echo "      - checking the seeder service account is created before the switch"
LOADED="$(extract_fn inbuxa_ensure_seeder_account)"
LOADED+=$'\n'"$(extract_fn inbuxa_account)"
LOADED+=$'\n'"$(extract_fn inbuxa_app_password_marker)"
eval "$LOADED"
account_log="$(mktemp)"
trap 'rm -f "$jmap_log" "$account_log"' EXIT
TALOS_CLOUD_DOMAIN="demo.talos-cloud.eu"
inbuxa_account() {
  if [ "${SEEDER_ACCOUNT_EXISTS:-no}" = yes ]; then
    jq -nc --arg role "${SEEDER_ACCOUNT_ROLE:-User}" '{
      id: "acct-9", name: "service-account-inbuxa-seeder",
      domainId: "dom-1", description: "Talos Cloud seeder service account",
      credentials: {}, roles: {"@type": $role}
    }'
  fi
}
inbuxa_jmap() {
  local calls="$1" method
  printf '%s\n' "$calls" >> "$account_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:Account/set)
      if jq -e '.[0][1].create.seeder' <<<"$calls" >/dev/null 2>&1; then
        jq -e '
          .[0][1].create.seeder
          | ."@type" == "User"
            and .name == "service-account-inbuxa-seeder"
            and .domainId == "dom-1"
            and .roles."@type" == "Admin"
            and ((.credentials // {}) | length) == 0
            and ((.credentials // {}) | to_entries | any(.value."@type" == "Password")) == false
        ' <<<"$calls" >/dev/null ||
          fail "the seeder account must be created with Admin and no password credential"
        jq -nc '[["x:Account/set", {created: {seeder: {id: "acct-9"}}}, "sc"]]'
      else
        jq -e '
          .[0][1].update["acct-9"]
          | .roles."@type" == "Admin" and (has("credentials") | not)
        ' <<<"$calls" >/dev/null ||
          fail "promoting the seeder account must patch only roles"
        jq -nc '[["x:Account/set", {updated: {"acct-9": null}}, "sr"]]'
      fi
      ;;
    *) return 1 ;;
  esac
}
SEEDER_ACCOUNT_EXISTS=no
inbuxa_ensure_seeder_account "dom-1" ||
  fail "a missing seeder service account must be created"
: > "$account_log"
SEEDER_ACCOUNT_EXISTS=yes SEEDER_ACCOUNT_ROLE=User
inbuxa_ensure_seeder_account "dom-1" ||
  fail "an existing seeder service account with the wrong role must be promoted"
grep -Fq '"roles":{"@type":"Admin"}' "$account_log" ||
  fail "promotion must grant the Admin role"
: > "$account_log"
SEEDER_ACCOUNT_EXISTS=yes SEEDER_ACCOUNT_ROLE=Admin
inbuxa_ensure_seeder_account "dom-1" ||
  fail "an existing Admin seeder service account must reconcile idempotently"
if grep -Fq '"x:Account/set"' "$account_log"; then
  fail "an existing Admin seeder account must not be rewritten"
fi

echo "      - checking service-token sign-in and password fallback ordering"
LOADED="$(extract_fn inbuxa_seeder_token)"
LOADED+=$'\n'"$(extract_fn inbuxa_authenticate)"
eval "$LOADED"
token_log="$(mktemp)"
trap 'rm -f "$jmap_log" "$account_log" "$token_log"' EXIT
secret_present_or_fail() { return 0; }
secret_value_or_fail() {
  case "$2" in
    client-id) printf '%s' "inbuxa-seeder" ;;
    client-secret) printf '%s' "test-client-secret" ;;
    issuer) printf '%s' "https://auth.demo.talos-cloud.eu/realms/talos-cloud" ;;
    *) return 1 ;;
  esac
}
curl() {
  printf '%s\n' "$*" >> "$token_log"
  printf '%s' '{"access_token":"kc-token"}'
  return 0
}
token="$(inbuxa_seeder_token)" || fail "the service token must be minted from the inbuxa-seeder Secret"
[ "$token" = "kc-token" ] || fail "the service token must be the access_token response"
grep -Fq 'grant_type=client_credentials' "$token_log" &&
  grep -Fq 'client_id=inbuxa-seeder' "$token_log" &&
  grep -Fq 'client_secret=test-client-secret' "$token_log" &&
  grep -Fq 'https://auth.demo.talos-cloud.eu/realms/talos-cloud/protocol/openid-connect/token' "$token_log" ||
  fail "the service token exchange must use client_credentials against the Secret issuer"

unset -f curl
inbuxa_seeder_token() { printf '%s' "kc-token"; }
inbuxa_sign_in() { printf '%s' "pw-token"; }
calls=""
inbuxa_token_accepted() {
  printf '%s\n' "$1" >> "$token_log"
  [ "$1" = "${ACCEPTED_TOKEN:-}" ]
}
: > "$token_log"
ACCEPTED_TOKEN="kc-token"
got="$(inbuxa_authenticate)" || fail "the Keycloak service token must authenticate while OIDC"
[ "$got" = "kc-token" ] || fail "the service token must win when accepted"
[ "$(cat "$token_log")" = "kc-token" ] ||
  fail "an accepted service token must not fall back to password sign-in"

: > "$token_log"
ACCEPTED_TOKEN="pw-token"
got="$(inbuxa_authenticate)" || fail "password PKCE must authenticate while the domain is internal"
[ "$got" = "pw-token" ] || fail "the password fallback must be used when the service token is refused"
[ "$(paste -sd, "$token_log")" = "kc-token,pw-token" ] ||
  fail "the fallback order must try the service token before the internal password sign-in"

: > "$token_log"
ACCEPTED_TOKEN=""
if got="$(inbuxa_authenticate)"; then
  fail "authentication must fail when both tokens are refused"
fi
[ -z "$got" ] || fail "a failed authentication must not print a token"

echo "      - checking the flip run keeps its already-issued token (DIR-8)"
reconcile_line="$(grep -n '^inbuxa_reconcile_domain()' "$SEED" | cut -d: -f1)"
token_line="$(grep -n 'INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)"' "$SEED" | awk -F: -v start="$reconcile_line" '$1 > start {print $1; exit}')"
directory_line="$(grep -n 'directory_id="$(inbuxa_reconcile_directory)"' "$SEED" | cut -d: -f1)"
seeder_line="$(grep -n 'inbuxa_ensure_seeder_account "${domain_id}"' "$SEED" | head -1 | cut -d: -f1)"
switch_line="$(grep -n 'inbuxa_reconcile_domain_directory "${domain_id}" "${directory_id}"' "$SEED" | head -1 | cut -d: -f1)"
[ -n "$token_line" ] && [ -n "$directory_line" ] && [ -n "$seeder_line" ] && [ -n "$switch_line" ] ||
  fail "the domain reconcile must authenticate, reconcile the directory, create the seeder account, then switch"
[ "$token_line" -lt "$directory_line" ] &&
  [ "$directory_line" -lt "$seeder_line" ] &&
  [ "$seeder_line" -lt "$switch_line" ] ||
  fail "the seeder must authenticate once, reconcile directory then seeder account, and switch last"
[ "$(grep -Fc 'INBUXA_ACCESS_TOKEN=' <<<"$(extract_fn inbuxa_reconcile_domain)")" -eq 1 ] ||
  fail "the domain reconcile must authenticate once and keep that token across the switch (DIR-8)"

echo "      - checking the pop3s listener reconcile sends valid JSON"
load_helpers inbuxa_reconcile_pop3s_listener inbuxa_jmap inbuxa_response_ok
INBUXA_ACCESS_TOKEN="token"
pop3s_set_log="$(mktemp)"
trap 'rm -f "$jmap_log" "$account_log" "$token_log" "$pop3s_set_log"' EXIT
inbuxa_jmap_request() { # <token> <calls>
  jq -e . >/dev/null 2>&1 <<<"$2" ||
    fail "the pop3s reconcile must send valid JSON method calls"
  case "$2" in
    *x:NetworkListener/query*)
      jq -nc --argjson list "${POP3S_LISTENERS:-[]}" '[
        ["x:NetworkListener/query",{"accountId":"b","ids":[]},"lq"],
        ["x:NetworkListener/get",{"accountId":"b","list":$list,"notFound":[]},"lg"]]' ;;
    *x:NetworkListener/set*)
      printf '%s\n' "$2" >> "$pop3s_set_log"
      printf '%s' '[["x:NetworkListener/set",{"accountId":"b","created":{"pop3s":{"id":"p1"}},"notCreated":{}},"lc"]]' ;;
    *) return 1 ;;
  esac
}
POP3S_LISTENERS='[]'
inbuxa_reconcile_pop3s_listener ||
  fail "the pop3s listener reconcile must add a missing pop3s listener"
grep -Fq '"x:NetworkListener/set"' "$pop3s_set_log" ||
  fail "a missing pop3s listener must be created"
POP3S_LISTENERS='[{"name":"pop3s","id":"p1"}]'
: > "$pop3s_set_log"
inbuxa_reconcile_pop3s_listener ||
  fail "the pop3s listener reconcile must keep an existing pop3s listener"
if [ -s "$pop3s_set_log" ]; then
  fail "an existing pop3s listener must not be rewritten"
fi
POP3S_LISTENERS='[{"name":"pop3s","id":null}]'
: > "$pop3s_set_log"
inbuxa_reconcile_pop3s_listener ||
  fail "the pop3s listener reconcile must handle a listener with no id"
grep -Fq '"x:NetworkListener/set"' "$pop3s_set_log" ||
  fail "a pop3s listener with no id must be treated as missing"

echo "      - checking the Keycloak list reader refuses an error body"
kc_all_src="$(awk '
  /^    kc_all\(\) \{/ { f = 1 }
  f { print }
  f && /^    \}$/ { exit }
' "$SEED")"
[ -n "$kc_all_src" ] || fail "the seeder must define kc_all"
eval "$kc_all_src"
kc() { printf '%s' '{"error":"HTTP 401 Unauthorized"}'; }
err="$(kc_all "/admin/realms/talos-cloud/groups" 2>&1 >/dev/null || true)"
grep -Fq 'the Keycloak admin API refused' <<<"$err" ||
  fail "kc_all must report the refusal (got: $err)"
grep -Fq 'HTTP 401 Unauthorized' <<<"$err" ||
  fail "kc_all must name the Keycloak error instead of failing in jq (got: $err)"
if kc_all "/admin/realms/talos-cloud/groups" >/dev/null 2>&1; then
  fail "kc_all must fail on a non-array answer"
fi
kc() { printf '%s' '{"errorMessage":"User not found"}'; }
err="$(kc_all "/admin/realms/talos-cloud/users" 2>&1 >/dev/null || true)"
grep -Fq 'User not found' <<<"$err" ||
  fail "kc_all must read Keycloak's errorMessage too (got: $err)"
kc() {
  case "$1" in
    *first=0*) jq -nc '[range(200) | {name: "g\(.)"}]' ;;
    *) printf '%s' '[{"name":"last"}]' ;;
  esac
}
all="$(kc_all "/admin/realms/talos-cloud/groups")" || fail "kc_all must read every page"
[ "$(jq 'length' <<<"$all")" = 201 ] ||
  fail "kc_all must merge both pages (got $(jq 'length' <<<"$all"))"

echo "      - checking Keycloak admin group -> Inbuxa role mapping"
LOADED="$(extract_fn inbuxa_admin_logins)"
LOADED+=$'\n'"$(extract_fn inbuxa_reconcile_account_role)"
LOADED+=$'\n'"$(extract_fn inbuxa_response_ok)"
eval "$LOADED"
PLATFORM_NAME="talos-cloud"
KADMIN_TOKEN="admin-token"
KADMIN="https://auth.demo.talos-cloud.eu/admin/realms/talos-cloud"
kc() { return 0; }
kc_all() {
  [ "${KADMIN_TOKEN:-}" = "fresh-token" ] || return 1
  case "$1" in
    "${KADMIN}/groups") printf '%s' '[{"id":"g-admins","name":"talos-cloud-admins"},{"id":"g-users","name":"talos-cloud-users"},{"id":"g-dup","name":"talos-cloud-admins"}]' ;;
    "${KADMIN}/groups/g-admins/members") printf '%s' '[{"username":"talos-cloud-admin@demo.talos-cloud.eu"}]' ;;
    *) return 1 ;;
  esac
}
: > "$token_log"
KADMIN_TOKEN="stale-token"
kadmin_token() { printf '%s\n' "renewed" >> "$token_log"; printf '%s' "fresh-token"; }
kc_all() { return 1; }
if out="$(inbuxa_admin_logins 2>&1)"; then
  fail "a refused Keycloak group list must fail the admin mapping"
fi
grep -Fq 'listing Keycloak groups failed' <<<"$out" ||
  fail "a refused Keycloak group list must be reported as such (got: $out)"
kc_all() {
  [ "${KADMIN_TOKEN:-}" = "fresh-token" ] || return 1
  case "$1" in
    "${KADMIN}/groups") printf '%s' '[{"id":"g-admins","name":"talos-cloud-admins"},{"id":"g-users","name":"talos-cloud-users"},{"id":"g-dup","name":"talos-cloud-admins"}]' ;;
    "${KADMIN}/groups/g-admins/members") printf '%s' '[{"username":"talos-cloud-admin@demo.talos-cloud.eu"}]' ;;
    *) return 1 ;;
  esac
}
admins="$(inbuxa_admin_logins)" || fail "the admin group members must be readable"
[ "$admins" = "talos-cloud-admin@demo.talos-cloud.eu" ] ||
  fail "the admin mapping must read the members of talos-cloud-admins (got: $admins)"
grep -Fqx renewed "$token_log" ||
  fail "the admin mapping must mint a fresh Keycloak admin token for the late pass"

# The 141 edge is size-dependent: a few thousand matching groups overflow the
# pipe buffer, so a jq|head pipeline fails under pipefail while a small list
# passes. Build a list past that size.
kc_all() {
  [ "${KADMIN_TOKEN:-}" = "fresh-token" ] || return 1
  case "$1" in
    "${KADMIN}/groups") jq -nc '[{"id":"g-admins","name":"talos-cloud-admins"}] + [range(4000) | {id: ("g-dup-" + ("x" * 100) + "-" + tostring), name: "talos-cloud-admins"}]' ;;
    "${KADMIN}/groups/g-admins/members") printf '%s' '[{"username":"talos-cloud-admin@demo.talos-cloud.eu"}]' ;;
    *) return 1 ;;
  esac
}
: > "$token_log"
KADMIN_TOKEN="fresh-token"
admins="$(inbuxa_admin_logins)" || fail "a large group list must not trip the pipefail/head edge"
[ "$admins" = "talos-cloud-admin@demo.talos-cloud.eu" ] ||
  fail "the first matching group must win on a large list (got: $admins)"
kc_all() {
  [ "${KADMIN_TOKEN:-}" = "fresh-token" ] || return 1
  case "$1" in
    "${KADMIN}/groups") printf '%s' '[{"id":"g-admins","name":"talos-cloud-admins"},{"id":"g-users","name":"talos-cloud-users"},{"id":"g-dup","name":"talos-cloud-admins"}]' ;;
    "${KADMIN}/groups/g-admins/members") printf '%s' '[{"username":"talos-cloud-admin@demo.talos-cloud.eu"}]' ;;
    *) return 1 ;;
  esac
}

: > "$jmap_log"
inbuxa_jmap() {
  local calls="$1" method
  printf '%s\n' "$calls" >> "$jmap_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  [ "$method" = "x:Account/set" ] || return 1
  jq -nc --arg id "$(jq -r '.[0][1].update | keys[0]' <<<"$calls")" \
    '[["x:Account/set", {updated: {($id): null}}, "r"]]'
}
inbuxa_reconcile_account_role '{"id":"acct-1","roles":{"@type":"User"},"credentials":{"0":{"@type":"AppPassword","credentialId":4}}}' "Admin" ||
  fail "a member promoted to talos-cloud-admins must become Inbuxa Admin"
jq -e '
  .[0][1].update["acct-1"]
  | .roles."@type" == "Admin"
    and (has("credentials") | not)
    and (keys == ["roles"])
' <<<"$(tail -n1 "$jmap_log")" >/dev/null ||
  fail "the role update must patch only roles and keep credentials intact"

: > "$jmap_log"
inbuxa_reconcile_account_role '{"id":"acct-2","roles":{"@type":"Admin"},"credentials":{"0":{"@type":"AppPassword","credentialId":5}}}' "User" ||
  fail "a removed admin must return to Inbuxa User"
jq -e '.[0][1].update["acct-2"] | .roles."@type" == "User" and (keys == ["roles"])' \
  <<<"$(tail -n1 "$jmap_log")" >/dev/null ||
  fail "demotion must patch only roles"
: > "$jmap_log"
inbuxa_reconcile_account_role '{"id":"acct-3","roles":{"@type":"Admin"},"credentials":{"0":{"@type":"AppPassword","credentialId":6}}}' "Admin" ||
  fail "an unchanged role must reconcile idempotently"
if grep -Fq '"x:Account/set"' "$jmap_log"; then
  fail "an unchanged role must not rewrite the account (keeps app-password credentials and avoids churn)"
fi

echo "      - checking ensure_accounts applies the group mapping without touching credentials"
LOADED="$(extract_fn inbuxa_ensure_accounts)"
LOADED+=$'\n'"$(extract_fn inbuxa_reserved_login)"
LOADED+=$'\n'"$(extract_fn inbuxa_admin_logins)"
LOADED+=$'\n'"$(extract_fn inbuxa_reconcile_account_role)"
LOADED+=$'\n'"$(extract_fn inbuxa_response_ok)"
eval "$LOADED"
TALOS_CLOUD_DOMAIN="demo.talos-cloud.eu"
users_json='[
  {"username":"talos-cloud-admin@demo.talos-cloud.eu","id":"u-admin"},
  {"username":"user1@demo.talos-cloud.eu","id":"u-1"}
]'
: > "$jmap_log"
inbuxa_has_credentials() { return 0; }
inbuxa_authenticate() { printf '%s' "token"; }
inbuxa_domain_id() { printf '%s' "dom-1"; }
inbuxa_domain_directory_id() { printf '%s' "${DOMAIN_DIRECTORY_ID:-}"; }
inbuxa_account() {
  case "$1" in
    talos-cloud-admin@*) printf '%s' '{"id":"acct-admin","name":"talos-cloud-admin","domainId":"dom-1","roles":{"@type":"User"},"credentials":{"0":{"@type":"Password","secret":"sha"}}}' ;;
    user1@*) printf '%s' '{"id":"acct-user1","name":"user1","domainId":"dom-1","roles":{"@type":"Admin"},"credentials":{"0":{"@type":"Password","secret":"shb"}}}' ;;
    newuser@*) [ "${NEW_ACCOUNT_EXISTS:-yes}" = yes ] && printf '%s' '{"id":"acct-new","name":"newuser","domainId":"dom-1","roles":{"@type":"User"},"credentials":{}}' || true ;;
    *) return 1 ;;
  esac
}
inbuxa_jmap() {
  local calls="$1" method id
  printf '%s\n' "$calls" >> "$jmap_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  [ "$method" = "x:Account/set" ] || return 1
  if jq -e '.[0][1].create.a' <<<"$calls" >/dev/null 2>&1; then
    jq -nc '[["x:Account/set", {created: {a: {id: "acct-new"}}}, "c"]]'
  else
    id="$(jq -r '.[0][1].update | keys[0]' <<<"$calls")"
    jq -nc --arg id "$id" '[["x:Account/set", {updated: {($id): null}}, "r"]]'
  fi
}
DOMAIN_DIRECTORY_ID=""
inbuxa_ensure_accounts || fail "role reconciliation over existing members must succeed"
jq -e '.[0][1].update["acct-admin"] | .roles."@type" == "Admin" and (keys == ["roles"])' \
  <<<"$(grep -F '"acct-admin"' "$jmap_log" | head -n1)" >/dev/null ||
  fail "talos-cloud-admin must get Admin without touching its credentials"
jq -e '.[0][1].update["acct-user1"] | .roles."@type" == "User" and (keys == ["roles"])' \
  <<<"$(grep -F '"acct-user1"' "$jmap_log" | head -n1)" >/dev/null ||
  fail "a non-admin member must get User without touching its credentials"

echo "      - checking new accounts on an OIDC domain omit the password credential (DIR-13)"
: > "$jmap_log"
users_json='[{"username":"newuser@demo.talos-cloud.eu","id":"u-new"}]'
NEW_ACCOUNT_EXISTS=no DOMAIN_DIRECTORY_ID="dir-1"
inbuxa_ensure_accounts || fail "creating a member mailbox on an OIDC domain must succeed"
created_call="$(head -n1 "$jmap_log")"
jq -e '
  .[0][1].create.a
  | (has("credentials") | not) and ((.credentials // {}) | length) == 0
    and .name == "newuser" and .domainId == "dom-1"
    and .roles."@type" == "User"
' <<<"$created_call" >/dev/null ||
  fail "an account created on an external directory must carry no password credential"
: > "$jmap_log"
NEW_ACCOUNT_EXISTS=no DOMAIN_DIRECTORY_ID=""
inbuxa_ensure_accounts || fail "creating a member mailbox on the internal directory must succeed"
created_call="$(head -n1 "$jmap_log")"
jq -e '
  .[0][1].create.a
  | .credentials["0"]."@type" == "Password"
    and ((.credentials["0"].secret // "") | length > 0)
' <<<"$created_call" >/dev/null ||
  fail "an account created on the internal directory keeps its random primary password"

echo "      - checking an unreadable admin group leaves roles alone and still provisions"
: > "$jmap_log"
users_json='[{"username":"newuser@demo.talos-cloud.eu","id":"u-new"}]'
NEW_ACCOUNT_EXISTS=no DOMAIN_DIRECTORY_ID="" KADMIN_TOKEN=""
inbuxa_ensure_accounts || fail "an unreadable Keycloak admin token must not stop mailbox provisioning"
jq -e '.[0][1].create.a | .roles."@type" == "User"' <<<"$(head -n1 "$jmap_log")" >/dev/null ||
  fail "a mailbox created while admin membership is unreadable must default to User"

echo "      - checking the declared-organisation reader"
LOADED="$(extract_fn declared_orgs)"
eval "$LOADED"
KADMIN_TOKEN="fresh-token"
KADMIN="https://auth.demo.talos-cloud.eu/admin/realms/talos-cloud"
kc_all() { return 1; }
if declared_orgs >/dev/null 2>&1; then
  fail "a refused group list must fail declared_orgs instead of reading as no organisations"
fi
kc_all() { printf '%s' '[{"name":"talos-cloud-admins"},{"name":"acme-admins"},{"name":"acme-users"}]'; }
orgs="$(declared_orgs)" || fail "declared_orgs must read the organisation groups"
[ "$orgs" = "acme" ] ||
  fail "declared_orgs must map <name>-admins to <name> and skip the platform (got: $orgs)"
[ "$(grep -Fc 'could not read the organisation groups from Keycloak' "$SEED")" -eq 2 ] ||
  fail "a refused organisation list must stop both derived-write paths"

echo "      - checking callers authenticate through the service-token dispatcher"
for fn in inbuxa_reconcile_domain inbuxa_ensure_accounts inbuxa_delete_account inbuxa_reconcile_sender nextcloud_reconcile_member_mail_passwords; do
  body="$(extract_fn "$fn")"
  grep -Fq 'INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)"' <<<"$body" ||
    fail "${fn} must authenticate through inbuxa_authenticate (service token with password fallback)"
done
if grep -Eq 'INBUXA_ACCESS_TOKEN="\$\(inbuxa_sign_in\)"' "$SEED"; then
  fail "no caller may sign in with only the internal password path"
fi
grep -Fq 'INBUXA_DIRECTORY_SSO="${INBUXA_DIRECTORY_SSO:-0}"' "$SEED" ||
  fail "the directory switch must default off"
grep -Fq 'from-literal=INBUXA_DIRECTORY_SSO="${INBUXA_DIRECTORY_SSO:-0}"' "$SECRETS" ||
  fail "the seeder-env Secret must carry INBUXA_DIRECTORY_SSO, defaulting off"

echo "      - checking the READMEs document the switch, rollback and break-glass"
grep -Fq 'INBUXA_DIRECTORY_SSO' src/apps/inbuxa/README.md &&
  grep -Fq 'directoryId' src/apps/inbuxa/README.md &&
  grep -Fq 'INBUXA_RECOVERY_MODE' src/apps/inbuxa/README.md &&
  grep -Fq 'INBUXA_RECOVERY_ADMIN' src/apps/inbuxa/README.md ||
  fail "the Inbuxa README must document the directory switch, rollback and recovery break-glass"
grep -Fq 'INBUXA_DIRECTORY_SSO' src/apps/inbuxa-admin/README.md &&
  grep -Fq 'INBUXA_ADMIN_AUTH_MODE' src/apps/inbuxa-admin/README.md &&
  grep -Fq 'INBUXA_RECOVERY_MODE' src/apps/inbuxa-admin/README.md ||
  fail "the Inbuxa Admin README must document both cutover flags and break-glass"
grep -Fq 'INBUXA_DIRECTORY_SSO' gitops/remote-template/NOTES.md &&
  grep -Fq 'INBUXA_ADMIN_AUTH_MODE' gitops/remote-template/NOTES.md ||
  fail "the remote NOTES must document both cutover flags"
for env in staging prod; do
  grep -Fq 'INBUXA_DIRECTORY_SSO' "gitops/$env/NOTES.md" ||
    fail "gitops/$env/NOTES.md must be re-rendered with the operator flags"
done
RUNBOOK="docs/runbooks/inbuxa-sso-cutover.md"
[ -f "$RUNBOOK" ] || fail "the Inbuxa SSO cutover runbook must exist at $RUNBOOK"
for doc in src/apps/inbuxa/README.md src/apps/inbuxa-admin/README.md src/apps/seeder/README.md \
  gitops/remote-template/NOTES.md; do
  grep -Fq 'docs/runbooks/inbuxa-sso-cutover.md' "$doc" ||
    fail "$doc must link the Inbuxa SSO cutover runbook"
done
for needle in INBUXA_DIRECTORY_SSO INBUXA_ADMIN_AUTH_MODE INBUXA_RECOVERY_MODE \
  INBUXA_RECOVERY_ADMIN INBUXA_MAIL_DERIVATION_KEY mail-derivation-key \
  smtp-password 'GITEA__mailer__PASSWD'; do
  grep -Fq "$needle" "$RUNBOOK" ||
    fail "the Inbuxa SSO cutover runbook must document $needle"
done

echo "    - Inbuxa OIDC directory contract is valid"
