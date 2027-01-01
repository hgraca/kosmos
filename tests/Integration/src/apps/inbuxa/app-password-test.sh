#!/usr/bin/env bash
# Inbuxa app passwords carry every member's Nextcloud Mail credential and the
# platform's no-reply sender credential; the seeder reconciles them by
# description fingerprint and retires the old derivation-key scheme.

set -euo pipefail

fail() {
  echo "INBUXA APP PASSWORD TEST FAILED: $1" >&2
  exit 1
}

SEED="src/scripts/seed-platform.sh"
NEXTCLOUD_SEED="src/apps/nextcloud/scripts/seed.sh"
[ -f "$SEED" ] || fail "missing $SEED"

echo "    - validating Inbuxa app password reconciliation"

echo "      - checking the seeder implements the JMAP app password helpers"
for fn in inbuxa_app_password_marker inbuxa_app_password_ids \
  inbuxa_app_password_id inbuxa_destroy_app_passwords inbuxa_create_app_password; do
  grep -Fq "${fn}()" "$SEED" || fail "the seeder must define ${fn}"
done
grep -Fq 'x:AppPassword/set' "$SEED" ||
  fail "the seeder must manage x:AppPassword through the JMAP registry"
grep -Fq 'accountId: $account' "$SEED" ||
  fail "the app password call must target the member's account"
grep -Fq 'INBUXA_APP_PASSWORD_LABEL_MEMBER=' "$SEED" &&
  grep -Fq 'INBUXA_APP_PASSWORD_LABEL_SENDER=' "$SEED" ||
  fail "member and sender credentials need distinct description labels"
grep -Fq 'sha256sum | cut -c1-12' "$SEED" ||
  fail "the description must carry a fingerprint of the generated secret"

echo "      - checking marker matching and rotation helpers"
extract_fn() { # <name>
  awk -v n="$1" '
    $0 ~ "^" n "\\(\\) \\{" {flag=1}
    flag {print}
    flag && /^}/ {exit}
  ' "$SEED"
}
helpers="$(extract_fn inbuxa_app_password_marker)"
helpers+=$'\n'"$(extract_fn inbuxa_app_password_ids)"
helpers+=$'\n'"$(extract_fn inbuxa_app_password_id)"
helpers+=$'\n'"$(extract_fn inbuxa_destroy_app_passwords)"
helpers+=$'\n'"$(extract_fn inbuxa_create_app_password)"
for fn in inbuxa_app_password_marker inbuxa_app_password_ids \
  inbuxa_app_password_id inbuxa_destroy_app_passwords inbuxa_create_app_password; do
  grep -Fq "${fn}()" <<<"$helpers" || fail "could not read ${fn} from $SEED"
done
eval "$helpers"

marker="$(inbuxa_app_password_marker "Talos Cloud Nextcloud Mail" "secret-one")"
expected_marker="Talos Cloud Nextcloud Mail $(printf '%s' "secret-one" | sha256sum | cut -c1-12)"
[ "$marker" = "$expected_marker" ] ||
  fail "the marker must be the label plus the secret fingerprint"
[ "$marker" != "$(inbuxa_app_password_marker "Talos Cloud Nextcloud Mail" "secret-two")" ] ||
  fail "different secrets must carry different fingerprints"

fixture="$(jq -nc --arg marker "$marker" '{
  id: "42",
  credentials: {
    "0": {"@type": "Password", "secret": "****"},
    "1": {"@type": "AppPassword", "credentialId": 1, "description": "Other"},
    "2": {"@type": "AppPassword", "credentialId": 2, "description": $marker},
    "3": {"@type": "ApiKey", "credentialId": 3, "description": "Talos Cloud Nextcloud Mail old"},
    "4": {"@type": "AppPassword", "credentialId": 4, "description": "Talos Cloud Nextcloud Mail stale"}
  }
}')"
[ "$(inbuxa_app_password_id "$fixture" "Talos Cloud Nextcloud Mail" "secret-one")" = "2" ] ||
  fail "a credential with the matching fingerprint must converge"
[ -z "$(inbuxa_app_password_id "$fixture" "Talos Cloud Nextcloud Mail" "secret-two")" ] ||
  fail "a mismatched stored secret must not match a credential"
[ -z "$(inbuxa_app_password_id "$fixture" "Talos Cloud Nextcloud Mail" "")" ] ||
  fail "an unreadable stored secret must not match a credential"
ids="$(inbuxa_app_password_ids "$fixture" "Talos Cloud Nextcloud Mail" | sort -n | paste -sd, -)"
[ "$ids" = "2,4" ] ||
  fail "label cleanup must select only app passwords carrying the label (got $ids)"

jmap_log="$(mktemp)"
trap 'rm -f "$jmap_log"' EXIT
inbuxa_jmap() {
  local calls="$1" method id
  printf '%s\n' "$calls" >> "$jmap_log"
  method="$(jq -r '.[0][0]' <<<"$calls")"
  case "$method" in
    x:AppPassword/set)
      if jq -e '.[0][1].create.app' <<<"$calls" >/dev/null 2>&1; then
        jq -nc '[["x:AppPassword/set", {created: {app: {id: 7, secret: "app_TEST_SECRET"}}}, "c"]]'
      elif jq -e '.[0][1].update' <<<"$calls" >/dev/null 2>&1; then
        id="$(jq -r '.[0][1].update | keys[0]' <<<"$calls")"
        jq -nc --arg id "$id" '[["x:AppPassword/set", {updated: {($id): null}}, "u"]]'
      else
        jq -nc '[["x:AppPassword/set", {destroyed: [7]}, "d"]]'
      fi
      ;;
    *) return 1 ;;
  esac
}
created_out="$(inbuxa_create_app_password "42" "Talos Cloud Nextcloud Mail")" ||
  fail "creating an app password must succeed against the registry"
created_id="${created_out%%$'\t'*}"
created_secret="${created_out#*$'\t'}"
[ "$created_id" = "7" ] && [ "$created_secret" = "app_TEST_SECRET" ] ||
  fail "creation must return the server-generated id and secret"
defined="$(grep -oE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$SEED" | sed 's/()//' | sort -u)"
for call in $(grep -oE 'inbuxa_[a-zA-Z0-9_]+' "$SEED" | sort -u); do
  case "$call" in
    inbuxa_available|inbuxa_mailboxes_ready) continue ;;
  esac
  grep -qx "$call" <<<"$defined" ||
    fail "the seeder calls undefined helper ${call}"
done
grep -Fq 'inbuxa_app_password_ids "${account_json}"' "$SEED" ||
  fail "the seeder must call the app-password listing helper by its defined name"
if grep -Fq 'inbuxa_account_app_password_ids' "$SEED"; then
  fail "an undefined app-password helper name would leave stale credentials behind"
fi
created_marker="$(inbuxa_app_password_marker "Talos Cloud Nextcloud Mail" "app_TEST_SECRET")"
grep -Fq '"accountId":"42"' "$jmap_log" &&
  grep -Fq "\"description\":\"${created_marker}\"" "$jmap_log" ||
  fail "creation must target the account and stamp the description fingerprint"
inbuxa_destroy_app_passwords "42" "7" ||
  fail "destroying a stale app password must succeed"

echo "      - checking the derivation-key scheme is retired"
grep -Fq 'nextcloud_reconcile_member_mail_passwords' "$SEED" ||
  fail "the seeder must reconcile member app passwords"
grep -Fq 'nextcloud_read_mail_passwords' "$SEED" ||
  fail "the seeder must read the stored Mail password before rotating"
grep -Fq 'nextcloud_set_mail_passwords' "$SEED" ||
  fail "the seeder must store the app password on the provisioned account"
grep -Fq 'Provisioning\Manager::class' "$SEED" ||
  fail "the seeder must set the password through Mail's provisioning manager"
grep -Fq 'updatePassword($user, $parts[1], $configs)' "$SEED" ||
  fail "the seeder must apply each app password without login input"
grep -Fq 'provisioning_id IS NOT NULL' "$SEED" ||
  fail "the seeder must only touch the provisioned Mail account"
grep -Fq 'provisionSingleUser($configs, $user)' "$SEED" ||
  fail "the seeder must provision each member's Mail account on its own"
if grep -Fq 'mail:provisioning:apply' "$SEED"; then
  fail "the seeder must not apply provisioning to every Nextcloud user"
fi
grep -Fq 'unprovisionSingleUser' "$SEED" ||
  fail "the seeder must drop a provisioned account left for a non-member"
[ "$(grep -Fc 'nextcloud_deprovision_non_members;' "$SEED")" -eq 2 ] ||
  fail "the seeder must call the non-member cleanup in both mail branches"
if grep -Eq 'hash_hmac|INBUXA_MAIL_DERIVATION_KEY|inbuxa_mail_password|inbuxa_mail_derivation_key|inbuxa_password_patch' "$SEED"; then
  fail "the seeder must not carry the retired derivation-key password scheme"
fi
# The retired key's name stays in plaintext inside SOPS-encrypted files, so a
# grep of the committed overlays reaches it; the environment files are derived
# from the tree so a new environment cannot slip past a literal list.
env_files="$(git ls-files \
  'gitops/*/manifests/talos-cloud/nextcloud/nextcloud-credentials.sops.yaml' \
  'gitops/*/manifests/talos-cloud/seeder/seeder-env.sops.yaml' \
  'gitops/*/manifests/talos-cloud/nextcloud/helmchart-values.yaml')"
[ -n "$env_files" ] || fail "no environment overlay files found for the retired-key guard"
retired_key_re='INBUXA_MAIL_DERIVATION_KEY|mail-derivation-key|local-mail-derivation'
retired_key_in() { # <file>; 0 retired key, 1 clean, 2 unreadable
  grep -Eq "$retired_key_re" "$1"
}
retired_key_guard_env() { # <root>; the .env's status, 1 when absent
  local file="$1/.env"
  [ -f "$file" ] || return 1
  retired_key_in "$file"
}
guard_files=(.env.dist "$SEED" "$NEXTCLOUD_SEED"
  src/scripts/local-secrets.sh
  src/apps/seeder/scripts/set-secrets.sh src/apps/nextcloud/scripts/set-secrets.sh
  src/apps/nextcloud/k8s/helmchart.yaml)
for f in "${guard_files[@]}" $env_files; do
  rc=0
  retired_key_in "$f" || rc=$?
  case "$rc" in
    0) fail "$f still names the retired mailbox derivation key" ;;
    1) ;;
    *) fail "could not scan $f for the retired mailbox derivation key" ;;
  esac
done
# The checkout's gitignored .env (absent in CI).
rc=0
retired_key_guard_env . || rc=$?
case "$rc" in
  0) fail ".env still names the retired mailbox derivation key" ;;
  1) ;;
  *) fail "could not scan .env for the retired mailbox derivation key" ;;
esac

echo "      - checking the retired-key guard reads a stale .env"
grep -Fq 'retired_key_guard_env .' "$0" ||
  fail "the retired-key guard must scan the checkout's .env"
guard_root="$(mktemp -d)"
trap 'rm -f "$jmap_log"; rm -rf "$guard_root"' EXIT
rc=0
retired_key_guard_env "$guard_root" || rc=$?
[ "$rc" -eq 1 ] || fail "an absent .env must read as clean (rc=$rc)"
printf 'INBUXA_MAIL_DERIVATION_KEY=stale\n' > "$guard_root/.env"
rc=0
retired_key_guard_env "$guard_root" || rc=$?
[ "$rc" -eq 0 ] || fail "a stale .env must name the retired key (rc=$rc)"
printf 'PLATFORM_DOMAIN=example\n' > "$guard_root/.env"
rc=0
retired_key_guard_env "$guard_root" || rc=$?
[ "$rc" -eq 1 ] || fail "a clean .env must read as clean (rc=$rc)"

echo "      - checking Nextcloud Mail keeps working on the new app password"
grep -Fq -- '--no-master-password' "$NEXTCLOUD_SEED" ||
  fail "the provisioning config must still use no master password"
grep -Fq -- '--smtp-user=' "$NEXTCLOUD_SEED" &&
  grep -Fq 'mail_provisioning_host="mail.${PLATFORM_DOMAIN}"' "$NEXTCLOUD_SEED" ||
  fail "the provisioning config keeps the Inbuxa mail host for members"
grep -Fq 'TALOS_CLOUD_SMTP_PASSWORD_FILE' src/apps/nextcloud/k8s/helmchart.yaml &&
  grep -Fq 'secretName: sites-mail' src/apps/nextcloud/k8s/helmchart.yaml &&
  grep -Fq 'fsGroup: 33' src/apps/nextcloud/k8s/helmchart.yaml &&
  grep -Fq 'zz-talos-cloud-smtp.config.php' src/apps/nextcloud/k8s/helmchart.yaml &&
  grep -Fq 'TALOS_CLOUD_SMTP_PASSWORD_FILE' gitops/demo/manifests/talos-cloud/nextcloud/helmchart-values.yaml &&
  grep -Fq 'fsGroup: 33' gitops/demo/manifests/talos-cloud/nextcloud/helmchart-values.yaml ||
  fail "Nextcloud must read the sender app password as www-data from the seeder-owned sites-mail Secret"
grep -Fq 'smtp4dev' "$SEED" ||
  fail "local smtp4dev must still receive the fixed development credential"

echo "      - checking the sender app password is distributed to every sender"
grep -Fq 'inbuxa_reconcile_sender' "$SEED" ||
  fail "the seeder must reconcile a no-reply app password"
grep -Fq 'INBUXA_APP_PASSWORD_LABEL_SENDER' "$SEED" ||
  fail "the sender app password needs its own description label"
grep -Fq 'reconcile_sites_mail_secret' "$SEED" ||
  fail "the seeder must write the sites-mail Secret"
grep -Fq 'keycloak_reconcile_smtp_password' "$SEED" &&
  grep -Fq 'smtpServer' "$SEED" &&
  grep -Fq -- '-X PUT' "$SEED" &&
  grep -Fq 'password: $password' "$SEED" ||
  fail "the seeder must update only the Keycloak realm smtpServer password through its Admin API"
grep -Fq 'for workload in sites sites-importer forgejo nextcloud' "$SEED" &&
  grep -Fq 'restart_sender_workload' "$SEED" &&
  grep -Fq 'talos-cloud-sender-roll-' "$SEED" ||
  fail "a rotated sender app password must roll every consuming deployment and retry failures"
grep -Fq 'secret_value_or_fail' "$SEED" &&
  grep -Fq 'secret_present_or_fail sites-mail' "$SEED" ||
  fail "a Secret read error must not look like a missing sender credential"
grep -Fq 'argocd.argoproj.io/tracking-id-' "$SEED" &&
  grep -Fq 'app.kubernetes.io/instance-' "$SEED" ||
  fail "the seeder must orphan sites-mail from Argo tracking metadata"
grep -Fq 'GITEA__mailer__PASSWD' src/apps/forgejo/k8s/forgejo.yaml &&
  grep -Fq 'name: sites-mail' src/apps/forgejo/k8s/forgejo.yaml ||
  fail "Forgejo must read the sender app password from sites-mail through the env override"
if grep -Eq '^PASSWD[[:space:]]*=' src/apps/forgejo/config/mailer-inbuxa.ini; then
  fail "the Forgejo Inbuxa mailer config must not embed an operator password"
fi
if grep -Fq 'INBUXA_SMTP_PASSWORD' src/apps/forgejo/scripts/render-config.sh \
  src/apps/keycloak/scripts/realm-attributes.sh \
  src/apps/keycloak/scripts/render-realm.sh \
  src/apps/nextcloud/scripts/set-secrets.sh \
  src/apps/sites/scripts/set-secrets.sh; then
  fail "senders must not read INBUXA_SMTP_PASSWORD any more"
fi
grep -Fq 'sites-mail' src/apps/sites/k8s/sites.yaml ||
  fail "Sites must keep consuming the sites-mail Secret"
if grep -Fq 'sites-mail.sops.yaml' gitops/local/manifests/talos-cloud/sites/secret-generator.yaml ||
  grep -Fq 'sites-mail.sops.yaml' gitops/demo/manifests/talos-cloud/sites/secret-generator.yaml ||
  grep -Fq 'sites-mail.sops.yaml' gitops/staging/manifests/talos-cloud/sites/secret-generator.yaml ||
  grep -Fq 'sites-mail.sops.yaml' gitops/prod/manifests/talos-cloud/sites/secret-generator.yaml; then
  fail "Argo must not own sites-mail from SOPS in any environment; the seeder owns it"
fi

grep -Fq 'REALM_SMTP_UPDATE="no"' src/apps/keycloak/scripts/realm-attributes.sh &&
  grep -Fq 'if [ "$5" = yes ]; then' src/apps/keycloak/scripts/bootstrap.sh ||
  fail "the Keycloak apply pass must leave the realm smtpServer password to the seeder where Inbuxa runs"
grep -Fq 'INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)"' <<<"$(awk '/^inbuxa_reconcile_sender\(\)/,/^}/' "$SEED")" &&
  grep -Fq 'INBUXA_ACCESS_TOKEN="$(inbuxa_authenticate)"' <<<"$(awk '/^nextcloud_reconcile_member_mail_passwords\(\)/,/^}/' "$SEED")" ||
  fail "the late app-password steps must mint a fresh Inbuxa bearer token"
grep -Fq 'display_errors", "stderr' "$SEED" &&
  grep -Fq 'new \stdClass()' "$SEED" ||
  fail "the Nextcloud password reader must keep stdout machine-parseable"
echo "      - checking existing mailboxes and old key config are documented"
grep -Fqi 'mailboxes keep working' src/apps/inbuxa/README.md &&
  grep -Fqi 'primary password is left untouched' src/apps/inbuxa/README.md ||
  fail "the Inbuxa README must document what happens to existing mailboxes"
grep -Fqi 'app password' src/apps/inbuxa/README.md &&
  grep -Fqi 'app password' src/apps/seeder/README.md &&
  grep -Fqi 'app password' src/apps/nextcloud/README.md ||
  fail "the READMEs must describe the app password flow"

echo "    - Inbuxa app password contract is valid"
