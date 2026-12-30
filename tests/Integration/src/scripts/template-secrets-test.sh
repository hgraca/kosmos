#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TEMPLATE SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that a template placeholder never becomes a real credential"

HELPER="src/scripts/template-secrets.sh"
[ -f "$HELPER" ] || fail "missing $HELPER"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
for arg in "$@"; do
  case "$arg" in
    --from-env-file=*)
      file="${arg#--from-env-file=}"
      [ ! -f "$file" ] || cat "$file" >> "$STUB_LOG"
      ;;
  esac
done
case " $* " in
  *" apply -f - "*) cat >/dev/null ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

# Runs one app script with a stub kubectl and a clean log. Stdin is closed, so
# a script that pipes into kubectl can never wait on the terminal the suite runs
# in. The caller exports the variables it needs; TALOS_CLOUD_ENV is left as set.
run_script() {
  local script="$1"
  shift
  : > "$TESTDIR/log"
  PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" TALOS_CLOUD_NAMESPACE=talos-cloud \
    bash "$script" "$@" </dev/null >"$TESTDIR/out" 2>&1
}

echo "      - checking the helper's rule"
# shellcheck source=src/scripts/template-secrets.sh
. "$HELPER"
# PROBE is read through the helper's indirect expansion.
export PROBE="CHANGE_ME_SOMETHING"
TALOS_CLOUD_ENV=local refuse_template_secret PROBE || fail "local keeps accepting the placeholder"
if TALOS_CLOUD_ENV=staging refuse_template_secret PROBE 2>/dev/null; then
  fail "a shared environment must refuse the placeholder"
fi
# An unset or empty TALOS_CLOUD_ENV means local, as it does in the Makefile.
env -u TALOS_CLOUD_ENV bash -c '. src/scripts/template-secrets.sh; refuse_template_secret PROBE' ||
  fail "an unset environment follows the platform default of local"
TALOS_CLOUD_ENV="" refuse_template_secret PROBE || fail "an empty environment follows the same default"
export PROBE="a-real-secret"
TALOS_CLOUD_ENV=staging refuse_template_secret PROBE || fail "a real value must pass in any environment"
export PROBE=""
TALOS_CLOUD_ENV=staging refuse_template_secret PROBE ||
  fail "an empty value is the caller's own check, not the helper's"
# A path the check cannot scan is never "no template credentials".
if TALOS_CLOUD_ENV=staging refuse_template_file "$TESTDIR" 2>/dev/null; then
  fail "a path that is not a readable file must fail closed"
fi

echo "      - checking the generate-and-keep placeholders stay exempt"
exempt_file="$TESTDIR/exempt.env"
printf '%s\n' \
  'EURO_OFFICE_JWT_SECRET=CHANGE_ME_EURO_OFFICE_JWT_SECRET' \
  'CROWDSEC_BOUNCER_KEY=CHANGE_ME_CROWDSEC_BOUNCER_KEY' \
  'TALK_SIGNALING_SECRET=CHANGE_ME_TALK_SIGNALING_SECRET' \
  'TALK_TURN_SECRET=CHANGE_ME_TALK_TURN_SECRET' \
  'TALK_INTERNAL_SECRET=CHANGE_ME_TALK_INTERNAL_SECRET' \
  'WHITEBOARD_JWT_SECRET=CHANGE_ME_WHITEBOARD_JWT_SECRET' >"$exempt_file"
TALOS_CLOUD_ENV=staging refuse_template_file "$exempt_file" ||
  fail "a generate-and-keep placeholder must pass the file rule outside local"
for var in EURO_OFFICE_JWT_SECRET CROWDSEC_BOUNCER_KEY TALK_SIGNALING_SECRET \
  TALK_TURN_SECRET TALK_INTERNAL_SECRET WHITEBOARD_JWT_SECRET; do
  grep -Fq "$var" Makefile || fail "$var must be exempt in the Makefile's placeholder guard"
done

echo "      - checking every app that writes a database password refuses the placeholder"
# The refusal has to be the guard's own message, not any early failure: a script
# that broke before reaching it must not read as "refused".
check_app_refuses() {
  local script="$1" label="$2" variable="$3"
  shift 3
  if run_script "$script" "$@"; then
    fail "$label accepted a template credential outside local"
  fi
  if [ -s "$TESTDIR/log" ]; then
    fail "$label wrote a Secret before refusing the placeholder"
  fi
  grep -Fq "ERROR: ${variable} still holds its template value" "$TESTDIR/out" ||
    fail "$label did not refuse ${variable} itself: $(head -1 "$TESTDIR/out")"
}

(
  export KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=secret KEYCLOAK_ADMIN_EMAIL=a@b.c
  export KEYCLOAK_POSTGRESQL_USERNAME=keycloak KEYCLOAK_POSTGRESQL_PASSWORD=CHANGE_ME_KEYCLOAK_POSTGRESQL_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/keycloak/scripts/set-secrets.sh "keycloak" KEYCLOAK_POSTGRESQL_PASSWORD
) || exit 1

(
  export FORGEJO_POSTGRESQL_USERNAME=forgejo FORGEJO_POSTGRESQL_PASSWORD=CHANGE_ME_FORGEJO_POSTGRESQL_PASSWORD
  export FORGEJO_SECRET_KEY=secret FORGEJO_INTERNAL_TOKEN=token
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/forgejo/scripts/set-secrets.sh "forgejo" FORGEJO_POSTGRESQL_PASSWORD
) || exit 1

(
  export NEXTCLOUD_ADMIN_USERNAME=admin NEXTCLOUD_ADMIN_PASSWORD=secret
  export NEXTCLOUD_POSTGRESQL_DATABASE=nextcloud NEXTCLOUD_POSTGRESQL_USERNAME=nextcloud
  export NEXTCLOUD_POSTGRESQL_PASSWORD=CHANGE_ME_NEXTCLOUD_POSTGRESQL_PASSWORD
  export NEXTCLOUD_VALKEY_PASSWORD=real-valkey-password
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/nextcloud/scripts/set-secrets.sh "nextcloud (database)" NEXTCLOUD_POSTGRESQL_PASSWORD
) || exit 1

(
  export NEXTCLOUD_ADMIN_USERNAME=admin NEXTCLOUD_ADMIN_PASSWORD=secret
  export NEXTCLOUD_POSTGRESQL_DATABASE=nextcloud NEXTCLOUD_POSTGRESQL_USERNAME=nextcloud
  export NEXTCLOUD_POSTGRESQL_PASSWORD=real-db-password
  export NEXTCLOUD_VALKEY_PASSWORD=CHANGE_ME_NEXTCLOUD_VALKEY_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/nextcloud/scripts/set-secrets.sh "nextcloud (cache)" NEXTCLOUD_VALKEY_PASSWORD
) || exit 1

(
  export EURO_OFFICE_POSTGRESQL_DATABASE=eurooffice EURO_OFFICE_POSTGRESQL_USERNAME=eurooffice
  export EURO_OFFICE_POSTGRESQL_PASSWORD=CHANGE_ME_EURO_OFFICE_POSTGRESQL_PASSWORD
  export EURO_OFFICE_JWT_SECRET=CHANGE_ME_EURO_OFFICE_JWT_SECRET
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/euro-office/scripts/set-secrets.sh "euro-office" EURO_OFFICE_POSTGRESQL_PASSWORD
) || exit 1

(
  export TALOS_CLOUD_CORE_POSTGRESQL_DATABASE=talos-cloud-core
  export TALOS_CLOUD_CORE_POSTGRESQL_USERNAME=talos_cloud_core
  export TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD=CHANGE_ME_TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/sites/scripts/set-secrets.sh "sites" TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD
) || exit 1

echo "      - checking the bootstrap refuses every consumer's placeholder, not a sample"
# Every consumer the template declares, so one dropped from the bootstrap's list
# fails here rather than provisioning a role with a public password.
env_consumers="$(grep -oE '^[A-Z0-9_]+_POSTGRESQL_DATABASE=' .env.dist | sed 's/_POSTGRESQL_DATABASE=//' | sort -u)"
[ -n "$env_consumers" ] || fail "no database consumer is declared in .env.dist"
for consumer in $env_consumers; do
  (
    for other in $env_consumers; do
      export "${other}_POSTGRESQL_DATABASE=db_${other}" "${other}_POSTGRESQL_USERNAME=user_${other}"
      export "${other}_POSTGRESQL_PASSWORD=real-password"
    done
    export "${consumer}_POSTGRESQL_PASSWORD=CHANGE_ME_${consumer}_POSTGRESQL_PASSWORD"
    export TALOS_CLOUD_ENV=staging
    check_app_refuses src/apps/postgresql/scripts/bootstrap.sh "postgresql bootstrap (${consumer})" \
      "${consumer}_POSTGRESQL_PASSWORD"
  ) || exit 1
done

echo "      - checking the config and install hooks refuse the placeholder too"
# Both render the consumer password into a file a pod reads, and both can be run
# on their own without going through set-secrets.
for secret in FORGEJO_POSTGRESQL_PASSWORD FORGEJO_SECRET_KEY FORGEJO_INTERNAL_TOKEN \
  FORGEJO_JWT_SECRET FORGEJO_LFS_JWT_SECRET; do
  (
    export FORGEJO_POSTGRESQL_DATABASE=forgejo FORGEJO_POSTGRESQL_USERNAME=forgejo
    export FORGEJO_POSTGRESQL_PASSWORD=db-secret FORGEJO_SECRET_KEY=instance-secret
    export FORGEJO_INTERNAL_TOKEN=internal-token
    export FORGEJO_JWT_SECRET=YS05YTZkM2M1QWJjZGVmZ2hpamttbm9wcXJzdHV2d3h5ejAxMjM0NTY3ODk
    export FORGEJO_LFS_JWT_SECRET=YS05YTZkM2M1QWJjZGVmZ2hpamttbm9wcXJzdHV2d3h5ejAxMjM0NTY3ODk
    export "${secret}=CHANGE_ME_${secret}"
    export TALOS_CLOUD_ENV=staging
    check_app_refuses src/apps/forgejo/scripts/render-config.sh "forgejo config render (${secret})" \
      "$secret" "$TESTDIR/app.ini"
  ) || exit 1
done

(
  export NEXTCLOUD_POSTGRESQL_DATABASE=nextcloud NEXTCLOUD_POSTGRESQL_USERNAME=nextcloud
  export NEXTCLOUD_POSTGRESQL_PASSWORD=CHANGE_ME_NEXTCLOUD_POSTGRESQL_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/nextcloud/scripts/bootstrap.sh "nextcloud bootstrap" \
    NEXTCLOUD_POSTGRESQL_PASSWORD
) || exit 1

echo "      - checking the rotation helper refuses a placeholder on its own"
# It is an executable entry point of its own, not only reached through a guard.
(
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/postgresql/scripts/set-role-password.sh "role rotation helper" \
    "the password for role eurooffice" eurooffice eurooffice CHANGE_ME_EURO_OFFICE_POSTGRESQL_PASSWORD
) || exit 1

echo "      - checking the remaining secret writers refuse the placeholder too"
(
  export KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=CHANGE_ME_KEYCLOAK_ADMIN_PASSWORD
  export KEYCLOAK_REALM_ADMIN_USERNAME=talos-cloud-admin TALOS_CLOUD_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud
  export OAUTH2_PROXY_CLIENT_SECRET=real-client-secret
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/seeder/scripts/set-secrets.sh "seeder (admin password)" KEYCLOAK_ADMIN_PASSWORD
) || exit 1

(
  export KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=real-admin-password
  export KEYCLOAK_REALM_ADMIN_USERNAME=talos-cloud-admin TALOS_CLOUD_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud
  export OAUTH2_PROXY_CLIENT_SECRET=CHANGE_ME_OAUTH2_PROXY_CLIENT_SECRET
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/seeder/scripts/set-secrets.sh "seeder (client secret)" OAUTH2_PROXY_CLIENT_SECRET
) || exit 1

for secret in OAUTH2_PROXY_CLIENT_SECRET OAUTH2_PROXY_COOKIE_SECRET; do
  (
    export OAUTH2_PROXY_CLIENT_SECRET=real-client-secret
    export OAUTH2_PROXY_COOKIE_SECRET=YS05YTZkM2M1QWJjZGVmZ2hpamttbm9wcXJzdHV2d3h5ejAxMjM0NTY3ODk
    export "${secret}=CHANGE_ME_${secret}"
    export TALOS_CLOUD_ENV=staging
    check_app_refuses src/apps/oauth2-proxy/scripts/set-secrets.sh "oauth2-proxy (${secret})" "$secret"
  ) || exit 1
done

for secret in GARAGE_ADMIN_TOKEN GARAGE_METRICS_TOKEN GARAGE_RPC_SECRET; do
  (
    export GARAGE_ADMIN_TOKEN=real-admin-token GARAGE_METRICS_TOKEN=real-metrics-token
    export GARAGE_RPC_SECRET=real-rpc-secret
    export "${secret}=CHANGE_ME_${secret}"
    export TALOS_CLOUD_ENV=staging
    check_app_refuses src/apps/garage/scripts/set-secrets.sh "garage (${secret})" "$secret"
  ) || exit 1
done

echo "      - checking the realm, the OIDC source and the seed refuse the placeholder"
for secret in KEYCLOAK_ADMIN_PASSWORD KEYCLOAK_REALM_ADMIN_PASSWORD \
  KEYCLOAK_USER_PASSWORD KEYCLOAK_USER2_PASSWORD \
  FORGEJO_OIDC_CLIENT_SECRET OAUTH2_PROXY_CLIENT_SECRET NEXTCLOUD_OIDC_CLIENT_SECRET \
  ARGOCD_OIDC_CLIENT_SECRET; do
  (
    export KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=real KEYCLOAK_ADMIN_EMAIL=a@b.c
    export KEYCLOAK_REALM_ADMIN_USERNAME=talos-cloud-admin KEYCLOAK_REALM_ADMIN_EMAIL=ra@b.c
    export KEYCLOAK_REALM_ADMIN_PASSWORD=real
    export KEYCLOAK_USER_USERNAME=user1 KEYCLOAK_USER_PASSWORD=real KEYCLOAK_USER_EMAIL=u1@b.c
    export KEYCLOAK_USER2_USERNAME=user2 KEYCLOAK_USER2_PASSWORD=real KEYCLOAK_USER2_EMAIL=u2@b.c
    export FORGEJO_OIDC_CLIENT_SECRET=real OAUTH2_PROXY_CLIENT_SECRET=real NEXTCLOUD_OIDC_CLIENT_SECRET=real
    export ARGOCD_OIDC_CLIENT_SECRET=real
    export "${secret}=CHANGE_ME_${secret}"
    export TALOS_CLOUD_ENV=staging
    check_app_refuses src/apps/keycloak/scripts/render-realm.sh "keycloak realm render (${secret})" \
      "$secret" "$TESTDIR/realm.json"
  ) || exit 1
done

(
  export TALOS_CLOUD_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud
  export FORGEJO_OIDC_CLIENT_ID=forgejo FORGEJO_OIDC_CLIENT_SECRET=CHANGE_ME_FORGEJO_OIDC_CLIENT_SECRET
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/forgejo/scripts/register-oidc.sh "forgejo OIDC registration" \
    FORGEJO_OIDC_CLIENT_SECRET
) || exit 1

(
  export TALOS_CLOUD_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud
  export NEXTCLOUD_OIDC_CLIENT_SECRET=CHANGE_ME_NEXTCLOUD_OIDC_CLIENT_SECRET
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/nextcloud/scripts/seed.sh "nextcloud seed" NEXTCLOUD_OIDC_CLIENT_SECRET
) || exit 1

echo "      - checking the OpenBao hooks refuse a template credential in the .env they copy"
# These read `.env` from disk rather than the environment, so the rule is asked
# over the file itself.
(
  probe="$TESTDIR/openbao"
  mkdir -p "$probe/src/apps/openbao/scripts" "$probe/src/scripts"
  cp src/apps/openbao/scripts/set-env-secret.sh src/apps/openbao/scripts/bootstrap.sh \
    "$probe/src/apps/openbao/scripts/"
  cp src/scripts/template-secrets.sh src/scripts/merge-env.sh "$probe/src/scripts/"
  printf 'KEYCLOAK_ADMIN_EMAIL=admin@example.com\nKEYCLOAK_ADMIN_PASSWORD=CHANGE_ME_KEYCLOAK_ADMIN_PASSWORD\n' >"$probe/.env.dist"
  printf 'KEYCLOAK_ADMIN_PASSWORD=real-password\n' >"$probe/.env"

  echo "      - checking OpenBao layers .env over the template default"
  : > "$TESTDIR/log"
  (cd "$probe" && env -i PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" \
    TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=staging \
    bash src/apps/openbao/scripts/set-env-secret.sh >"$TESTDIR/out" 2>&1) ||
    fail "an .env override must let the merged file pass in staging"
  grep -Fq 'KEYCLOAK_ADMIN_EMAIL=admin@example.com' "$TESTDIR/log" ||
    fail "the merged secret must carry the .env.dist default"
  grep -Fq 'KEYCLOAK_ADMIN_PASSWORD=real-password' "$TESTDIR/log" ||
    fail "the merged secret must carry the .env override"
  if grep -Fq 'CHANGE_ME' "$TESTDIR/log"; then
    fail "the merged secret must not carry a value .env overrode"
  fi

  echo "      - checking OpenBao lets the caller environment beat both files"
  : > "$TESTDIR/log"
  (cd "$probe" && env -i PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" \
    TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=staging KEYCLOAK_ADMIN_EMAIL=caller@example.com \
    bash src/apps/openbao/scripts/set-env-secret.sh >"$TESTDIR/out" 2>&1) ||
    fail "a caller value must reach the OpenBao secret"
  grep -Fq 'KEYCLOAK_ADMIN_EMAIL=caller@example.com' "$TESTDIR/log" ||
    fail "the merged secret must carry the caller value"
  : > "$TESTDIR/log"
  (cd "$probe" && env -i PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" \
    TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=staging KEYCLOAK_ADMIN_EMAIL= \
    bash src/apps/openbao/scripts/set-env-secret.sh >"$TESTDIR/out" 2>&1) ||
    fail "an explicitly empty caller value must reach the OpenBao secret"
  grep -Fxq 'KEYCLOAK_ADMIN_EMAIL=' "$TESTDIR/log" ||
    fail "the merged secret must keep the empty caller value"

  echo "      - checking OpenBao refuses a placeholder only in .env.dist"
  rm "$probe/.env"
  for hook in set-env-secret.sh bootstrap.sh; do
    : > "$TESTDIR/log"
    if (cd "$probe" && env -i PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" \
      TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=staging \
      bash "src/apps/openbao/scripts/${hook}" >"$TESTDIR/out" 2>&1); then
      fail "openbao ${hook} accepted a template credential outside local"
    fi
    if [ -s "$TESTDIR/log" ]; then
      fail "openbao ${hook} touched the cluster before refusing the placeholder"
    fi
    grep -Fq 'KEYCLOAK_ADMIN_PASSWORD' "$TESTDIR/out" ||
      fail "openbao ${hook} did not name the template credential it refused"
    grep -Fq '.env.dist' "$TESTDIR/out" ||
      fail "openbao ${hook} must name the merged files it refused"
  done
  # The env hook is the one that finishes without a cluster to talk to.
  (cd "$probe" && env -i PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" \
    TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=local \
    bash src/apps/openbao/scripts/set-env-secret.sh >/dev/null 2>&1) ||
    fail "local keeps accepting the placeholder in set-env-secret.sh"

  echo "      - checking OpenBao accepts a missing .env as no overrides"
  printf 'KEYCLOAK_ADMIN_EMAIL=admin@example.com\nKEYCLOAK_ADMIN_PASSWORD=real-from-dist\n' >"$probe/.env.dist"
  : > "$TESTDIR/log"
  (cd "$probe" && env -i PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" \
    TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=staging \
    bash src/apps/openbao/scripts/set-env-secret.sh >/dev/null 2>&1) ||
    fail "a missing .env must leave the .env.dist defaults usable"
  grep -Fq 'KEYCLOAK_ADMIN_PASSWORD=real-from-dist' "$TESTDIR/log" ||
    fail "the merged secret must carry the .env.dist value without .env"

  echo "      - checking OpenBao fails closed without .env.dist"
  rm "$probe/.env.dist"
  : > "$TESTDIR/log"
  if (cd "$probe" && env -i PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" \
    TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=staging \
    bash src/apps/openbao/scripts/bootstrap.sh >"$TESTDIR/out" 2>&1); then
    fail "openbao bootstrap must fail when .env.dist is missing"
  fi
  if [ -s "$TESTDIR/log" ]; then
    fail "openbao bootstrap touched the cluster without a .env.dist"
  fi
  grep -Fq '.env.dist' "$TESTDIR/out" ||
    fail "openbao bootstrap must name .env.dist when it is missing"
) || exit 1

echo "      - checking the seed pass and the instance key refuse the placeholder"
# The CronJob runs the seed pass straight from the seeder Secret.
(
  export KEYCLOAK_ADMIN_PASSWORD=CHANGE_ME_KEYCLOAK_ADMIN_PASSWORD
  export OAUTH2_PROXY_CLIENT_SECRET=real-client-secret
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/scripts/seed-platform.sh "seed pass (admin password)" KEYCLOAK_ADMIN_PASSWORD
) || exit 1

(
  export KEYCLOAK_ADMIN_PASSWORD=real-admin-password
  export OAUTH2_PROXY_CLIENT_SECRET=CHANGE_ME_OAUTH2_PROXY_CLIENT_SECRET
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/scripts/seed-platform.sh "seed pass (client secret)" OAUTH2_PROXY_CLIENT_SECRET
) || exit 1

# The instance key is refused in local too: set-secrets refuses it there.
(
  export FORGEJO_POSTGRESQL_DATABASE=forgejo FORGEJO_POSTGRESQL_USERNAME=forgejo
  export FORGEJO_POSTGRESQL_PASSWORD=db-secret
  export FORGEJO_SECRET_KEY=CHANGE_ME_FORGEJO_SECRET_KEY
  export FORGEJO_INTERNAL_TOKEN=internal-token
  export FORGEJO_JWT_SECRET=YS05YTZkM2M1QWJjZGVmZ2hpamttbm9wcXJzdHV2d3h5ejAxMjM0NTY3ODk
  export FORGEJO_LFS_JWT_SECRET=YS05YTZkM2M1QWJjZGVmZ2hpamttbm9wcXJzdHV2d3h5ejAxMjM0NTY3ODk
  export TALOS_CLOUD_ENV=local
  if run_script src/apps/forgejo/scripts/render-config.sh "$TESTDIR/app.ini"; then
    fail "the instance key must be refused in local too"
  fi
  grep -Fq 'ERROR: FORGEJO_SECRET_KEY still holds its template value' "$TESTDIR/out" ||
    fail "the refusal must name FORGEJO_SECRET_KEY"
) || exit 1

echo "      - checking the Makefile refuses template credentials before any hook runs"
(
  export STUB_PASSWORD=CHANGE_ME_STUB_PASSWORD
  if TALOS_CLOUD_ENV=staging make -s .require-real-secrets >"$TESTDIR/make.out" 2>&1; then
    fail "the Makefile must refuse a template credential outside local"
  fi
  grep -Fq STUB_PASSWORD "$TESTDIR/make.out" ||
    fail "the refusal must name every offending credential"
  TALOS_CLOUD_ENV=local make -s .require-real-secrets ||
    fail "local keeps accepting the placeholder"
  # An empty environment is local, as the helper reads it.
  TALOS_CLOUD_ENV="" make -s .require-real-secrets ||
    fail "an empty TALOS_CLOUD_ENV must follow the platform default of local"
) || exit 1

echo "      - checking the Makefile hands the environment to every hook it runs"
# make exports TALOS_CLOUD_ENV when it came from .env or the command line; a hook
# reached another way must still see it, or the guard reads as local.
grep -Fq 'TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" "$$script_path"' Makefile ||
  fail "the config hooks must be handed TALOS_CLOUD_ENV"
grep -Fq 'TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" src/apps/valkey/scripts/set-app-secrets.sh' Makefile ||
  fail "the valkey per-consumer hook must be handed TALOS_CLOUD_ENV"
grep -Fq '"TALOS_CLOUD_ENV=${TALOS_CLOUD_ENV}"' src/scripts/local-secrets.sh ||
  fail "the local seeder-env secret must carry TALOS_CLOUD_ENV"
grep -Fq 'https://auth.talos-cloud.local/realms/talos-cloud' \
  gitops/local/manifests/talos-cloud/forgejo/register-oidc-job.yaml ||
  fail "the Forgejo OIDC registration Job must carry the environment's issuer"
grep -Fq 'TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" src/scripts/reset-credentials.sh' Makefile ||
  fail "the reset script must be handed TALOS_CLOUD_ENV"

(
  export TRAEFIK_DASHBOARD_USER=admin
  export TRAEFIK_DASHBOARD_PASSWORD=CHANGE_ME_TRAEFIK_DASHBOARD_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/traefik/scripts/set-secrets.sh "traefik dashboard" TRAEFIK_DASHBOARD_PASSWORD
) || exit 1

echo "      - checking the cache's own passwords refuse the placeholder too"
(
  export VALKEY_ADMIN_PASSWORD=CHANGE_ME_VALKEY_ADMIN_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/valkey/scripts/set-secrets.sh "valkey admin" VALKEY_ADMIN_PASSWORD
) || exit 1

(
  export VALKEY_ADMIN_PASSWORD=real-admin-password
  export NEXTCLOUD_VALKEY_PASSWORD=CHANGE_ME_NEXTCLOUD_VALKEY_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/valkey/scripts/set-secrets.sh "valkey consumer ACL" NEXTCLOUD_VALKEY_PASSWORD
) || exit 1

(
  export APP=nextcloud NEXTCLOUD_VALKEY_PASSWORD=CHANGE_ME_NEXTCLOUD_VALKEY_PASSWORD
  export TALOS_CLOUD_ENV=staging
  check_app_refuses src/apps/valkey/scripts/set-app-secrets.sh "valkey per-consumer secret" NEXTCLOUD_VALKEY_PASSWORD
) || exit 1

echo "      - checking local still applies with a placeholder database password"
(
  export KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=secret KEYCLOAK_ADMIN_EMAIL=a@b.c
  export KEYCLOAK_POSTGRESQL_USERNAME=keycloak KEYCLOAK_POSTGRESQL_PASSWORD=CHANGE_ME_KEYCLOAK_POSTGRESQL_PASSWORD
  export TALOS_CLOUD_ENV=local
  run_script src/apps/keycloak/scripts/set-secrets.sh ||
    fail "local is one developer's cluster: the placeholder stays usable"
) || exit 1

echo "    - template credentials are refused outside local"
