#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "FORGEJO MAIL TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating forgejo's mail transport"

TEMPLATE="src/apps/forgejo/config/app.ini.template"
RENDER="src/apps/forgejo/scripts/render-config.sh"

[ -f "$TEMPLATE" ] || fail "Missing config template: $TEMPLATE"
[ -f "$RENDER" ] || fail "Missing renderer: $RENDER"

echo "      - checking the committed template carries no transport"
# A committed transport would point a deployment at a host it does not have, so
# the mailer is decided per environment exactly like the realm's.
if grep -Eq '^\[mailer\]' "$TEMPLATE"; then
  fail "the template must not carry a [mailer] section"
fi
if ! grep -Fq '__NOTIFY_MAIL_SETTING__' "$TEMPLATE"; then
  fail "the template must leave notification mail to the environment"
fi

render_for() { # <env> <out>
  (cd "$probe" && env \
    TALOS_CLOUD_ENV="$1" \
    FORGEJO_POSTGRESQL_DATABASE=forgejo \
    FORGEJO_POSTGRESQL_USERNAME=forgejo \
    FORGEJO_POSTGRESQL_PASSWORD=db-secret \
    FORGEJO_SECRET_KEY=instance-secret \
    FORGEJO_INTERNAL_TOKEN=internal-token \
    FORGEJO_JWT_SECRET=jwt-secret \
    FORGEJO_LFS_JWT_SECRET=lfs-jwt-secret \
    bash src/apps/forgejo/scripts/render-config.sh "$2")
}

# The renders run on a stand-in tree built from these files, so a parked inbox
# in the real checkout cannot fail a test about a configuration valid there.
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
mkdir -p "$probe/src/apps/forgejo/config" "$probe/src/apps/forgejo/scripts" \
  "$probe/src/apps/smtp4dev" "$probe/src/apps/inbuxa" "$probe/src/scripts"
cp src/apps/forgejo/config/app.ini.template src/apps/forgejo/config/mailer.ini \
  src/apps/forgejo/config/mailer-inbuxa.ini "$probe/src/apps/forgejo/config/"
cp src/apps/forgejo/scripts/render-config.sh "$probe/src/apps/forgejo/scripts/"
cp src/scripts/app-applies.sh "$probe/src/scripts/"
cp src/scripts/template-secrets.sh "$probe/src/scripts/"
printf 'local\n' >"$probe/src/apps/smtp4dev/ENVIRONMENTS"
printf 'staging\nprod\n' >"$probe/src/apps/inbuxa/ENVIRONMENTS"

local_ini="$(mktemp)"
staging_ini="$(mktemp)"
prod_ini="$(mktemp)"
parked_ini="$(mktemp)"
trap 'rm -rf "$probe"; rm -f "$local_ini" "$staging_ini" "$prod_ini" "$parked_ini"' EXIT

render_for local "$local_ini" || fail "app.ini does not render for local"
render_for staging "$staging_ini" || fail "app.ini does not render for staging"
render_for prod "$prod_ini" || fail "app.ini does not render for prod"

mailer_section() { # <file>
  awk '/^\[mailer\]/{found=1} found' "$1"
}

echo "      - checking local mail goes to the dev inbox"
[ -n "$(mailer_section "$local_ini")" ] || fail "the local app.ini must carry a mailer"
for setting in \
  'ENABLED = true' \
  'PROTOCOL = smtp' \
  'SMTP_ADDR = smtp4dev' \
  'SMTP_PORT = 1025' \
  'FROM = no-reply@talos-cloud.local'; do
  mailer_section "$local_ini" | grep -Fq "$setting" || fail "the local mailer must set: $setting"
done
if ! grep -Fq 'ENABLE_NOTIFY_MAIL = true' "$local_ini"; then
  fail "notifications must be mailed under local, or the inbox only ever sees the provider's mail"
fi
# smtp4dev takes plain SMTP without credentials; a TLS or auth setting here is a
# transport that would fail against it.
if mailer_section "$local_ini" | grep -Eq '^(USER|PASSWD|SEND_AS_PLAIN_TEXT) '; then
  fail "the dev mailer must not authenticate"
fi

echo "      - checking shared environments submit through Inbuxa"
for env in staging prod; do
  case "$env" in
    staging) realm="$staging_ini" ;;
    prod) realm="$prod_ini" ;;
  esac
  [ -n "$(mailer_section "$realm")" ] || fail "$env must carry the Inbuxa mailer"
  for setting in \
    'ENABLED = true' \
    'PROTOCOL = smtps' \
    'SMTP_ADDR = mail.talos-cloud.local' \
    'SMTP_PORT = 465' \
    'FROM = no-reply@talos-cloud.local' \
    'USER = no-reply@talos-cloud.local'; do
    mailer_section "$realm" | grep -Fq "$setting" || fail "$env mailer must set: $setting"
  done
  if mailer_section "$realm" | grep -Eq '^PASSWD[[:space:]]*='; then
    fail "$env mailer must not embed an operator password; the seeder supplies GITEA__mailer__PASSWD"
  fi
  if ! grep -Fq 'ENABLE_NOTIFY_MAIL = true' "$realm"; then
    fail "$env must mail notifications through Inbuxa"
  fi
done
grep -Fq 'GITEA__mailer__PASSWD' src/apps/forgejo/k8s/forgejo.yaml &&
  grep -Fq 'name: sites-mail' src/apps/forgejo/k8s/forgejo.yaml &&
  grep -Fq 'key: password' src/apps/forgejo/k8s/forgejo.yaml ||
  fail "the forgejo Deployment must take GITEA__mailer__PASSWD from the seeder-owned sites-mail Secret"

echo "      - checking a parked inbox renders no transport in local"
: >"$probe/src/apps/smtp4dev/DISABLED"
render_for local "$parked_ini" || fail "app.ini does not render with the inbox parked"
[ -z "$(mailer_section "$parked_ini")" ] || fail "a parked inbox must not be mailed"
if grep -Fq 'ENABLE_NOTIFY_MAIL = true' "$parked_ini"; then
  fail "a parked inbox must not ask for notification mail"
fi
rm -f "$probe/src/apps/smtp4dev/DISABLED"

echo "      - checking no mail host other than the environment's server is named"
for host in $(grep -hoE 'SMTP_ADDR[[:space:]]*=[[:space:]]*[^[:space:]]+' "$local_ini" | sed -E 's/.*=[[:space:]]*//'); do
  [ "$host" = "smtp4dev" ] || fail "the local transport points at $host, not smtp4dev"
done
for file in "$staging_ini" "$prod_ini"; do
  for host in $(grep -hoE 'SMTP_ADDR[[:space:]]*=[[:space:]]*[^[:space:]]+' "$file" | sed -E 's/.*=[[:space:]]*//'); do
    [ "$host" = "mail.talos-cloud.local" ] || fail "a shared transport points at $host, not Inbuxa's mail host"
  done
done
# The demo runs no mail server and carries no mailer.
demo_ini="$(mktemp)"
trap 'rm -rf "$probe"; rm -f "$local_ini" "$staging_ini" "$prod_ini" "$parked_ini" "$demo_ini"' EXIT
render_for demo "$demo_ini" || fail "app.ini does not render for demo"
[ -z "$(mailer_section "$demo_ini")" ] || fail "the demo must carry no mailer: no mail server runs there"

echo "    - forgejo mail transport is valid"
