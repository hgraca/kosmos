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

echo "      - checking Mail keeps the seeder password through an OIDC login"
PATCH="src/apps/nextcloud/app/patches/mail-provisioning-empty-password.sed"
[ -f "$PATCH" ] || fail "missing the Mail empty-password patch: $PATCH"
grep -Fq 'mail-provisioning-empty-password.sed' src/apps/nextcloud/Dockerfile ||
  fail "the Nextcloud image must apply the Mail empty-password patch"
grep -Fq 'apps/mail/lib/Service/Provisioning/Manager.php' src/apps/nextcloud/Dockerfile ||
  fail "the patch must target Mail's provisioning password sync"
fixture="$(mktemp -d)"
printf '\t\t} elseif ($password === null) {\n' > "$fixture/Manager.php"
sed -i -f "$PATCH" "$fixture/Manager.php" ||
  fail "the Mail empty-password patch did not run"
grep -Fq "} elseif (\$password === null || \$password === '') {" "$fixture/Manager.php" ||
  fail "the patch must ignore an empty login password in Mail's provisioning sync"
cp "$fixture/Manager.php" "$fixture/first"
sed -i -f "$PATCH" "$fixture/Manager.php" ||
  fail "the Mail empty-password patch must be idempotent"
cmp -s "$fixture/first" "$fixture/Manager.php" ||
  fail "applying the Mail empty-password patch twice must not change it again"
rm -f "$fixture/Manager.php" "$fixture/first"

echo "      - checking Mail's middleware provisions only member addresses"
MPATCH="src/apps/nextcloud/app/patches/mail-provisioning-members-only.sed"
[ -f "$MPATCH" ] || fail "missing the Mail members-only patch: $MPATCH"
grep -Fq 'mail-provisioning-members-only.sed' src/apps/nextcloud/Dockerfile ||
  fail "the Nextcloud image must apply the Mail members-only patch"
grep -Fq 'apps/mail/lib/Http/Middleware/ProvisioningMiddleware.php' src/apps/nextcloud/Dockerfile ||
  fail "the patch must target Mail's provisioning middleware"
printf '\t\t$user = $this->userSession->getUser();\n' > "$fixture/ProvisioningMiddleware.php"
sed -i -f "$MPATCH" "$fixture/ProvisioningMiddleware.php" ||
  fail "the Mail members-only patch did not run"
grep -Fq "strpos(\$user->getUID(), '@') === false" "$fixture/ProvisioningMiddleware.php" ||
  fail "the middleware must skip a user whose uid is not an address"
cp "$fixture/ProvisioningMiddleware.php" "$fixture/middleware-first"
sed -i -f "$MPATCH" "$fixture/ProvisioningMiddleware.php" ||
  fail "the Mail members-only patch must be idempotent"
cmp -s "$fixture/middleware-first" "$fixture/ProvisioningMiddleware.php" ||
  fail "applying the Mail members-only patch twice must not change it again"
rm -f "$fixture/ProvisioningMiddleware.php" "$fixture/middleware-first"
rmdir "$fixture"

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
if grep -Fq 'INBUXA_MAIL_PASSWORD' "$SEED"; then
  fail "the Nextcloud seed must not take a shared mailbox master password"
fi
grep -Fq 'rollout restart deployment/nextcloud' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "a changed SMTP transport or credential must restart the Nextcloud pod"
if grep -Eq 'mail-derivation-key|INBUXA_MAIL_DERIVATION_KEY' src/apps/nextcloud/scripts/set-secrets.sh; then
  fail "the credentials secret must not carry the retired derivation key"
fi
grep -Fq 'SMTP_PASSWORD_FILE' src/apps/nextcloud/k8s/helmchart.yaml &&
  grep -Fq 'secretName: sites-mail' src/apps/nextcloud/k8s/helmchart.yaml ||
  fail "Nextcloud must take the sender app password from the seeder-owned sites-mail Secret"
if grep -Fq -- '--master-password' "$SEED"; then
  fail "the provisioned account must not use a shared master password"
fi
grep -Fq -- '--no-master-password' "$SEED" ||
  fail "the provisioning config must declare that it uses no master password"
grep -Fq -- '--no-ldap-aliases' "$SEED" ||
  fail "the provisioning config must keep LDAP alias provisioning off"
grep -Fq '.masterPasswordEnabled == false and (.masterPassword // null) == null' "$SEED" ||
  fail "the seed must require the provisioning config to have no master password"
grep -Fq 'multiple wildcard mail provisioning configurations exist; refusing to pick one' "$SEED" ||
  fail "the seed must refuse an ambiguous wildcard provisioning config"

echo "      - checking the seeder applies provisioning and leaves accounts alone"
grep -Fq '. src/scripts/app-applies.sh' "$PLATFORM_SEED" ||
  fail "the seeder must use the shared app-applies rule to know when smtp4dev runs"
grep -Fq 'smtp4dev_available' "$PLATFORM_SEED" ||
  fail "mail provisioning belongs to the environments that run smtp4dev"
grep -Fq 'provisionSingleUser($configs, $user)' "$PLATFORM_SEED" ||
  fail "the seeder must provision each member's Mail account on its own"
if grep -Fq 'mail:provisioning:apply' "$PLATFORM_SEED"; then
  fail "the seeder must not apply provisioning to every Nextcloud user"
fi
grep -Fq 'unprovisionSingleUser' "$PLATFORM_SEED" ||
  fail "the seeder must drop a provisioned account left for a non-member"
grep -Fq 'nextcloud_reconcile_member_mail_passwords' "$PLATFORM_SEED" ||
  fail "the seeder must reconcile member Mail app passwords"
grep -Fq 'nextcloud_read_mail_passwords' "$PLATFORM_SEED" ||
  fail "the seeder must read the stored Mail password before rotating"
grep -Fq 'nextcloud_set_mail_passwords' "$PLATFORM_SEED" ||
  fail "the seeder must store the app password on provisioned accounts"
grep -Fq 'Provisioning\Manager::class' "$PLATFORM_SEED" ||
  fail "the seeder must set the password through Mail's provisioning manager"
grep -Fq 'updatePassword($user, $parts[1], $configs)' "$PLATFORM_SEED" ||
  fail "the seeder must apply each member's app password without login input"
grep -Fq 'provisioning_id IS NOT NULL' "$PLATFORM_SEED" ||
  fail "the seeder must only touch the provisioned Mail account"
if grep -Eq 'hash_hmac|nextcloud_apply_mail_passwords|INBUXA_MAIL_DERIVATION_KEY' "$PLATFORM_SEED"; then
  fail "the seeder must not keep the retired derivation-key Mail sync"
fi
grep -Fq 'the mail provisioning still uses a master password' "$PLATFORM_SEED" ||
  fail "the seeder must refuse a provisioning config that still has a master password"
grep -Fq 'multiple wildcard mail provisioning configurations' "$PLATFORM_SEED" ||
  fail "the seeder must refuse an ambiguous wildcard provisioning config"
if grep -Fq 'mail:account:delete' "$PLATFORM_SEED"; then
  fail "the seeder must not delete a Mail account with the account CLI"
fi
[ "$(grep -Fc 'nextcloud_deprovision_non_members;' "$PLATFORM_SEED")" -eq 2 ] ||
  fail "the seeder must call the non-member cleanup in both mail branches"
grep -Fq 'refusing to unprovision any Mail account' "$PLATFORM_SEED" ||
  fail "the non-member cleanup must refuse to act on an empty member list"
grep -Fq 'could not unprovision the non-member Mail account of' "$PLATFORM_SEED" ||
  fail "the non-member cleanup must verify the account is gone before reporting it dropped"
grep -Fq '&first=${first}&max=200' "$PLATFORM_SEED" &&
  grep -Fq 'first=$((first + 200))' "$PLATFORM_SEED" ||
  fail "the realm member list must be read a page at a time, not one capped response"
[ "$(grep -Fc 'realm_member_usernames | nextcloud_deprovision_non_members' "$PLATFORM_SEED")" -eq 2 ] ||
  fail "deprovisioning must read the realm's own member list, not the provisioning projection"
if grep -Fq 'mail:account:create-imap' "$PLATFORM_SEED"; then
  fail "the seeder must not create an editable Mail account directly"
fi
if grep -Fq 'mail_accounts SET provisioning_id' "$PLATFORM_SEED"; then
  fail "the seeder must not rewrite an existing Mail account"
fi
grep -Fq 'app-applies.sh /app/src/scripts/app-applies.sh' "$SEEDER_DOCKERFILE" ||
  fail "the seeder image must carry the shared app-applies rule"

echo "    - Nextcloud Mail app and dashboard default are valid"
