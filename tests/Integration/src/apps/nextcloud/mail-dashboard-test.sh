#!/usr/bin/env bash
# shellcheck disable=SC2016  # script variables are matched literally

set -euo pipefail

fail() {
  echo "NEXTCLOUD MAIL AND DASHBOARD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Nextcloud Mail app and dashboard default"

DOCKERFILE="src/apps/nextcloud/Dockerfile"
CHART="src/apps/nextcloud/k8s/helmchart.yaml"
SEED="src/apps/nextcloud/scripts/seed.sh"
PLATFORM_SEED="src/scripts/seed-platform.sh"
SEEDER_DOCKERFILE="src/apps/seeder/Dockerfile"

echo "      - checking the Mail app is baked in from a pinned release"
docker_loop="$(grep -E '^[[:space:]]*for app in .*eurooffice-v[0-9]' "$DOCKERFILE")" ||
  fail "the apps the release does not ship are unpacked from pinned releases"
grep -Eq -- 'mail-v[0-9]+\.[0-9]+\.[0-9]+( |;)' <<<"$docker_loop" ||
  fail "the Mail app must be baked in from an exact pinned release (mail-vX.Y.Z)"
if grep -rEq 'app:install' src/apps/nextcloud; then
  fail "no app may be installed at run time: the image carries them"
fi

echo "      - checking the app arrives on an existing instance"
hook="$(awk '/before-starting:/,/extraEnv:/' "$CHART")"
grep -Eq 'for app in .*mail' <<<"$hook" ||
  fail "the before-starting hook must copy the Mail app onto the instance"
grep -Fq 'mail' <<<"$(grep -E '^for app in .*; do$' "$SEED")" ||
  fail "the seed must enable the Mail app on every apply"

echo "      - checking the dashboard default is Upcoming events then Mail"
grep -Fq 'occ config:app:set dashboard layout --value=calendar,mail' "$SEED" ||
  fail "the dashboard default must be calendar,mail (events left, mail right)"

echo "      - checking the Talos Cloud account is provisioned, not editable"
grep -Fq 'occ config:app:set mail allow_new_mail_accounts --type=boolean --value=true' "$SEED" ||
  fail "the seed must keep members free to add their own mail accounts"
grep -Fq '. src/scripts/app-applies.sh' "$SEED" ||
  fail "the seed must use the shared app-applies rule to know when smtp4dev runs"
grep -Fq 'smtp4dev_available' "$SEED" ||
  fail "the Talos Cloud mail provisioning belongs to the environments with smtp4dev"
grep -Fq 'mail:provisioning:list --json' "$SEED" ||
  fail "the seed must read the existing provisioning configuration"
grep -Fq 'mail:provisioning:create' "$SEED" ||
  fail "the seed must create the Talos Cloud mail provisioning configuration"
grep -Fq 'mail:provisioning:update' "$SEED" ||
  fail "the seed must converge an existing provisioning configuration"
grep -Fq -- "--provisioning-domain='*'" "$SEED" ||
  fail "the provisioning config must match every member"
grep -Fq -- "--email-template='%USERID%'" "$SEED" ||
  fail "the provisioned email must be the member's issued Talos Cloud address"
grep -Fq -- "--imap-user='%USERID%'" "$SEED" ||
  fail "the provisioned IMAP login must be the issued Talos Cloud address"
grep -Fq 'mail_provisioning_host="smtp4dev"' "$SEED" ||
  fail "the local provisioned account must read smtp4dev's IMAP host"
grep -Fq 'mail_provisioning_imap_port=1143' "$SEED" ||
  fail "the local provisioned account must read smtp4dev's IMAP port"
grep -Fq 'mail_provisioning_ssl_mode="none"' "$SEED" ||
  fail "the local provisioned account must read smtp4dev's IMAP without TLS"
grep -Fq -- "--smtp-user='%USERID%'" "$SEED" ||
  fail "the provisioned SMTP login must be the issued Talos Cloud address"
grep -Fq 'mail_provisioning_smtp_port=1025' "$SEED" ||
  fail "the local provisioned account must send through smtp4dev's SMTP port"
grep -Fq 'mail_provisioning_host="mail.${PLATFORM_DOMAIN}"' "$SEED" ||
  fail "the shared provisioned account must read Inbuxa's mail host"
grep -Fq 'mail_provisioning_imap_port=993' "$SEED" ||
  fail "the shared provisioned account must read Inbuxa's IMAPS port"
grep -Fq 'mail_provisioning_smtp_port=465' "$SEED" ||
  fail "the shared provisioned account must submit through Inbuxa's submissions port"
grep -Fq 'mail_provisioning_ssl_mode="ssl"' "$SEED" ||
  fail "the shared provisioned account must use implicit TLS"
grep -Fq 'INBUXA_MAIL_PASSWORD' "$SEED" ||
  fail "the shared provisioning must take its master password from Inbuxa's secret"
grep -Fq 'rollout restart deployment/nextcloud' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "a changed SMTP transport or credential must restart the Nextcloud pod"
grep -Fq 'mail-master-password' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "the credentials secret must carry the shared mailbox password"
grep -Fq -- '--master-password' "$SEED" ||
  fail "the provisioned account needs a master password: OIDC users have no login password"
grep -Fq -- "--master-user=''" "$SEED" ||
  fail "the provisioning config must pin the empty master user"
grep -Fq -- '--no-ldap-aliases' "$SEED" ||
  fail "the provisioning config must keep LDAP alias provisioning off"
grep -Fq '.masterPasswordEnabled == true and .masterPassword != null' "$SEED" ||
  fail "the seed must not treat an empty master password as converged"
grep -Fq 'multiple wildcard mail provisioning configurations exist; refusing to pick one' "$SEED" ||
  fail "the seed must refuse an ambiguous wildcard provisioning config"

echo "      - checking the seeder applies provisioning and leaves accounts alone"
grep -Fq '. src/scripts/app-applies.sh' "$PLATFORM_SEED" ||
  fail "the seeder must use the shared app-applies rule to know when smtp4dev runs"
grep -Fq 'smtp4dev_available' "$PLATFORM_SEED" ||
  fail "mail provisioning belongs to the environments that run smtp4dev"
grep -Fq 'mail:provisioning:apply' "$PLATFORM_SEED" ||
  fail "the seeder must provision every member's Mail account"
grep -Fq 'nextcloud_apply_mail_passwords' "$PLATFORM_SEED" ||
  fail "the seeder must store the master password on provisioned accounts"
grep -Fq 'Provisioning\Manager::class' "$PLATFORM_SEED" ||
  fail "the seeder must set the password through Mail's provisioning manager"
grep -Fq 'updatePassword($user, null, $configs)' "$PLATFORM_SEED" ||
  fail "the seeder must apply the master password without login input"
grep -Fq 'no usable master password configured' "$PLATFORM_SEED" ||
  fail "the seeder must refuse to apply passwords with no master password"
grep -Fq 'multiple wildcard mail provisioning configurations' "$PLATFORM_SEED" ||
  fail "the seeder must refuse an ambiguous wildcard provisioning config"
if grep -Fq 'mail:account:delete' "$PLATFORM_SEED"; then
  fail "the seeder must never delete a Mail account"
fi
if grep -Fq 'mail:account:create-imap' "$PLATFORM_SEED"; then
  fail "the seeder must not create an editable Mail account directly"
fi
if grep -Fq 'mail_accounts SET provisioning_id' "$PLATFORM_SEED"; then
  fail "the seeder must not rewrite an existing Mail account"
fi
grep -Fq 'app-applies.sh /app/src/scripts/app-applies.sh' "$SEEDER_DOCKERFILE" ||
  fail "the seeder image must carry the shared app-applies rule"

echo "    - Nextcloud Mail app and dashboard default are valid"
