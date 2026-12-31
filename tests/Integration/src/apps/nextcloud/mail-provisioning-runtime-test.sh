#!/usr/bin/env bash
# shellcheck disable=SC2016  # the PHP snippet is matched literally
# requires-cluster: reads the seeded instance's Mail configuration through occ
# The seed provisions the Talos Cloud account for every member; this asks the running
# instance whether the configuration landed.

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh

fail() {
  echo "NEXTCLOUD MAIL PROVISIONING RUNTIME TEST FAILED: $1" >&2
  exit 1
}

echo "    - probing the Talos Cloud mail provisioning on the seeded instance"
if ! smtp4dev_available; then
  echo "      skipped: smtp4dev does not run in ${TALOS_CLOUD_ENV:-local}"
  exit 0
fi

occ() {
  "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-talos-cloud}" exec -i -c nextcloud deployment/nextcloud -- \
    runuser -u www-data -- php /var/www/html/occ "$@"
}

provisionings="$(occ mail:provisioning:list --json 2>/dev/null)" ||
  fail "could not read the instance's mail provisioning configurations"

jq -e '
  map(select(.provisioningDomain == "*")) as $configs |
  ($configs | length) == 1 and ($configs[0] |
    .emailTemplate == "%USERID%" and .imapUser == "%USERID%" and .smtpUser == "%USERID%" and
    .imapHost == "smtp4dev" and .imapPort == 1143 and .imapSslMode == "none" and
    .smtpHost == "smtp4dev" and .smtpPort == 1025 and .smtpSslMode == "none" and
    .masterPasswordEnabled == false and (.masterPassword // null) == null and
    (.masterUser // "") == "" and
    .sieveEnabled == false and .ldapAliasesProvisioning == false)' <<<"$provisionings" >/dev/null ||
  fail "the Talos Cloud mail provisioning configuration must match the seed's contract"

allowed="$(occ config:app:get mail allow_new_mail_accounts 2>/dev/null | tr -d '\r')"
case "$allowed" in
  1 | true) ;;
  *) fail "members must stay free to add their own mail accounts, got: ${allowed}" ;;
esac

members="$(occ user:list --output=json --limit=0 2>/dev/null |
  jq -r 'keys[] | select(contains("@"))' | sort)" ||
  fail "could not read the Nextcloud user list"
[ -n "${members}" ] || fail "no Talos Cloud member user exists on the instance"

provisioned="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-talos-cloud}" exec -i -c nextcloud deployment/nextcloud -- \
  runuser -u www-data -- php -r '
require "/var/www/html/lib/base.php";
$prefix = \OC::$server->get(\OCP\IConfig::class)->getSystemValueString("dbtableprefix", "oc_");
$db = \OC::$server->get(\OCP\IDBConnection::class);
foreach ($db->executeQuery("SELECT DISTINCT user_id FROM {$prefix}mail_accounts WHERE provisioning_id IS NOT NULL")->fetchAll() as $row) {
    echo $row["user_id"], "\n";
}' 2>/dev/null)" || fail "could not read the provisioned Mail accounts"

while IFS= read -r member; do
  [ -n "${member}" ] || continue
  grep -Fxq -- "${member}" <<<"${provisioned}" ||
    fail "member ${member} has no provisioned Mail account"
done <<<"${members}"

# A provisioned account for a user who is not a member (the break-glass admin,
# a uid without an address) is exactly what the seeder must not leave behind —
# and what Mail's middleware used to re-create on any request.
stray=""
while IFS= read -r uid; do
  [ -n "${uid}" ] || continue
  grep -Fxq -- "${uid}" <<<"${members}" || stray="${stray} ${uid}"
done <<<"${provisioned}"
[ -z "${stray}" ] ||
  fail "provisioned Mail accounts for non-members:${stray}"

passwordless="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-talos-cloud}" exec -i -c nextcloud deployment/nextcloud -- \
  runuser -u www-data -- php -r '
require "/var/www/html/lib/base.php";
$prefix = \OCP\Server::get(\OCP\IConfig::class)->getSystemValueString("dbtableprefix", "oc_");
$db = \OCP\Server::get(\OCP\IDBConnection::class);
foreach ($db->executeQuery("SELECT user_id FROM {$prefix}mail_accounts WHERE provisioning_id IS NOT NULL AND (inbound_password IS NULL OR outbound_password IS NULL)")->fetchAll() as $row) {
    echo $row["user_id"], "\n";
}' 2>/dev/null)" || fail "could not read the provisioned Mail passwords"

[ -z "${passwordless}" ] ||
  fail "provisioned Mail accounts without a password: $(tr '\n' ' ' <<<"${passwordless}")"

echo "    - the Talos Cloud mail provisioning is configured and applied"
