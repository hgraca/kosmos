#!/usr/bin/env bash
# Every member gets a unique mailbox password derived from the platform key and
# their Keycloak user id; there is no shared mailbox password and no per-member
# secret to store.

set -euo pipefail

fail() {
  echo "INBUXA MAIL PASSWORD TEST FAILED: $1" >&2
  exit 1
}

SEED="src/scripts/seed-platform.sh"
NEXTCLOUD_SEED="src/apps/nextcloud/scripts/seed.sh"
[ -f "$SEED" ] || fail "missing $SEED"
[ -f "$NEXTCLOUD_SEED" ] || fail "missing $NEXTCLOUD_SEED"

echo "    - validating per-member mailbox password derivation"

echo "      - checking the seeder derives a safe deterministic password"
grep -Fq 'inbuxa_mail_password()' "$SEED" ||
  fail "the seeder must define the per-member password derivation"
grep -Fq 'openssl dgst -sha256 -hmac' "$SEED" ||
  fail "the derivation must be HMAC-SHA256"
grep -Fq "openssl base64 -A | tr '+/' '-_' | tr -d '='" "$SEED" ||
  fail "the derivation must encode base64url without padding"
grep -Fq 'inbuxa_mail_password "${user_id}"' "$SEED" ||
  fail "Inbuxa accounts must be created with the member's derived password"
grep -Fq 'inbuxa_ensure_accounts' "$SEED" ||
  fail "the seeder must reconcile the mailboxes"
grep -Fq 'credentials/\($passwords[0].key)/secret' "$SEED" ||
  fail "an existing mailbox under another key must have its password converged"
grep -Fq 'marker="Talos Cloud member mailbox $(printf '\''%s'\'' "${password}" | sha256sum | cut -c1-12)"' "$SEED" ||
  fail "the convergence marker must fingerprint the derived password"
grep -Fq 'nextcloud-credentials mail-derivation-key does not match the seeder' "$SEED" ||
  fail "the seeder must refuse to reconcile while the two derivation keys differ"
grep -Fq 'talos-cloud-mail-key-hash' "$SEED" ||
  fail "a rotated derivation key must roll the Nextcloud pod"
if grep -Fq 'INBUXA_MAIL_PASSWORD' "$SEED"; then
  fail "the seeder must not carry a shared mailbox password"
fi

fn="$(awk '/^inbuxa_mail_derivation_key\(\) \{/{flag=1} flag{print} flag && /^\}/{exit}' "$SEED")"
fn="${fn}"$'\n'"$(awk '/^inbuxa_mail_password\(\) \{/{flag=1} flag{print} flag && /^\}/{exit}' "$SEED")"
grep -Fq 'inbuxa_mail_derivation_key()' <<<"$fn" ||
  fail "could not read inbuxa_mail_derivation_key from $SEED"
grep -Fq 'inbuxa_mail_password()' <<<"$fn" ||
  fail "could not read inbuxa_mail_password from $SEED"
run_derived() { # <key> <keycloak id> [environment]
  local key="$1" uid="$2" env_name="${3:-staging}"
  (
    export TALOS_CLOUD_ENV="$env_name"
    export INBUXA_MAIL_DERIVATION_KEY="$key"
    export PLATFORM_NAME=talos-cloud
    eval "$fn"
    inbuxa_mail_password "$uid"
  )
}
key="test-platform-key-0123456789abcdef"
uid="01234567-89ab-cdef-0123-456789abcdef"
derived="$(run_derived "$key" "$uid")" || fail "the derivation failed for a valid key"
expected="$(python3 - "$key" "$uid" <<'PY'
import base64, hashlib, hmac, sys
key, uid = sys.argv[1].encode(), sys.argv[2].encode()
print(base64.urlsafe_b64encode(hmac.new(key, uid, hashlib.sha256).digest()).decode().rstrip("="))
PY
)"
[ "$derived" = "$expected" ] ||
  fail "the derived password must be base64url(HMAC-SHA256(key, keycloak id))"
[[ "$derived" =~ ^[A-Za-z0-9_-]{43}$ ]] ||
  fail "the derived password must be 43 safe base64url characters (got '$derived')"
other="$(run_derived "$key" "other-keycloak-id")" || fail "the derivation failed for a second member"
[ "$derived" != "$other" ] ||
  fail "different members must get different mailbox passwords"
[ "$(run_derived "$key" "$uid")" = "$derived" ] ||
  fail "the derivation must be deterministic"
local_derived="$(run_derived "CHANGE_ME_INBUXA_MAIL_DERIVATION_KEY" "$uid" local)" ||
  fail "local smtp4dev must fall back to a local derivation key"
local_expected="$(run_derived "talos-cloud-local-mail-derivation" "$uid" staging)" ||
  fail "the local derivation fallback key did not derive"
[ "$local_derived" = "$local_expected" ] ||
  fail "the local fallback must derive from the shared local key"
grep -Fq 'PLATFORM_NAME:-talos-cloud}-local-mail-derivation' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "the Nextcloud secret writer must use the local derivation fallback"
if run_derived "CHANGE_ME_INBUXA_MAIL_DERIVATION_KEY" "$uid" staging >/dev/null 2>&1; then
  fail "the template placeholder must not derive a mailbox password outside local"
fi
if run_derived "" "$uid" staging >/dev/null 2>&1; then
  fail "an empty derivation key must not derive a mailbox password outside local"
fi

echo "      - checking the Inbuxa update patch targets the password credential"
patch_fn="$(awk '/^inbuxa_password_patch\(\) \{/{flag=1} flag{print} flag && /^\}/{exit}' "$SEED")"
[ -n "$patch_fn" ] || fail "could not read inbuxa_password_patch from $SEED"
pwfile="$(mktemp)"
printf '%s' "derived-secret" > "$pwfile"
run_patch() { # <account json>
  (
    eval "$patch_fn"
    inbuxa_password_patch "$pwfile" "marker"
  ) <<<"$1"
}
patch_zero="$(run_patch '{"id":"a","credentials":{"0":{"@type":"Password","secret":"old","otpAuth":{}}}}')" ||
  fail "the Inbuxa update patch failed for a password credential at 0"
[ "$(jq -r '."credentials/0/secret"' <<<"$patch_zero")" = "derived-secret" ] ||
  fail "the update patch must write credentials/0/secret in place"
[ "$(jq -r '.description' <<<"$patch_zero")" = "marker" ] ||
  fail "the update patch must record the convergence marker"
patch_other="$(run_patch '{"id":"a","credentials":{"0":{"@type":"ApiKey","secret":"k"},"2":{"@type":"Password","secret":"old"}}}')" ||
  fail "the Inbuxa update patch failed for a password credential at a later key"
[ "$(jq -r '."credentials/2/secret"' <<<"$patch_other")" = "derived-secret" ] ||
  fail "the update patch must write the existing password credential's own key"
if jq -e 'has("credentials/0")' <<<"$patch_other" >/dev/null 2>&1; then
  fail "the update patch must not replace an unrelated credential at 0"
fi
rm -f "$pwfile"

echo "      - checking Nextcloud Mail derives the same value per member"
grep -Fq 'hash_hmac("sha256", $parts[1], $key, true)' "$SEED" ||
  fail "Nextcloud Mail must derive the member password with HMAC-SHA256"
grep -Fq 'rtrim(strtr(base64_encode(hash_hmac("sha256", $parts[1], $key, true)), "+/", "-_"), "=")' "$SEED" ||
  fail "Nextcloud Mail must derive and encode the password as base64url"
if command -v php >/dev/null 2>&1; then
  php_line="$(grep -F 'rtrim(strtr(base64_encode(hash_hmac("sha256", $parts[1], $key, true)), "+/", "-_"), "=")' "$SEED" || true)"
  [ -n "$php_line" ] ||
    fail "could not read the Nextcloud Mail derivation expression"
  php_derived="$(KCID="$uid" KEY="$key" MAIL_PASSWORD_EXPR="$php_line" php -r '$key = getenv("KEY"); $parts = ["uid", getenv("KCID")]; eval(getenv("MAIL_PASSWORD_EXPR")); echo $password;')" ||
    fail "the Nextcloud Mail derivation did not run"
  [ "$php_derived" = "$derived" ] ||
    fail "the shell and Nextcloud Mail derivations disagree"
fi
grep -Fq 'getenv("INBUXA_MAIL_DERIVATION_KEY")' "$SEED" ||
  fail "Nextcloud Mail must read the platform derivation key"
grep -Fq 'updatePassword($user, $password, $configs)' "$SEED" ||
  fail "Nextcloud Mail must store the per-member derived password"
if grep -Fq 'updatePassword($user, null, $configs)' "$SEED"; then
  fail "Nextcloud Mail must not apply a shared master password"
fi
grep -Fq -- '--no-master-password' "$NEXTCLOUD_SEED" ||
  fail "the Nextcloud Mail provisioning config must not use a master password"
if grep -Fq -- '--master-password' "$NEXTCLOUD_SEED"; then
  fail "the Nextcloud Mail provisioning config must not use a master password"
fi

echo "      - checking the secret names and docs describe the derivation key"
grep -Fq 'INBUXA_MAIL_DERIVATION_KEY=CHANGE_ME_INBUXA_MAIL_DERIVATION_KEY' .env.dist ||
  fail ".env.dist must declare the derivation key"
grep -Fq 'INBUXA_MAIL_DERIVATION_KEY' src/apps/seeder/scripts/set-secrets.sh ||
  fail "seeder-env must carry the derivation key"
grep -Fq 'mail-derivation-key' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "nextcloud-credentials must carry the derivation key"
grep -Fq 'name: INBUXA_MAIL_DERIVATION_KEY' src/apps/nextcloud/k8s/helmchart.yaml ||
  fail "the Nextcloud deployment must expose the derivation key to the password sync"
grep -Fq 'key: mail-derivation-key' src/apps/nextcloud/k8s/helmchart.yaml ||
  fail "the Nextcloud deployment must read the renamed secret key"
for f in .env.dist "$SEED" "$NEXTCLOUD_SEED" \
  src/apps/inbuxa/README.md src/apps/seeder/README.md src/apps/nextcloud/README.md \
  src/apps/nextcloud/scripts/set-secrets.sh src/apps/nextcloud/k8s/helmchart.yaml \
  src/apps/seeder/scripts/set-secrets.sh gitops/remote-template/NOTES.md; do
  if grep -Eq 'INBUXA_MAIL_PASSWORD|mail-master-password' "$f"; then
    fail "$f still names the retired shared mailbox password"
  fi
done
for f in gitops/demo/manifests/talos-cloud/nextcloud/helmchart-values.yaml \
  gitops/demo/manifests/talos-cloud/nextcloud/bootstrap-job.yaml \
  gitops/staging/manifests/talos-cloud/nextcloud/helmchart-values.yaml \
  gitops/staging/manifests/talos-cloud/nextcloud/bootstrap-job.yaml \
  gitops/prod/manifests/talos-cloud/nextcloud/helmchart-values.yaml \
  gitops/prod/manifests/talos-cloud/nextcloud/bootstrap-job.yaml \
  gitops/staging/NOTES.md gitops/prod/NOTES.md; do
  if grep -Eq 'INBUXA_MAIL_PASSWORD|mail-master-password' "$f"; then
    fail "$f still names the retired shared mailbox password"
  fi
done

echo "      - checking the Nextcloud password sync refuses any master password"
config_loop="$(awk '/foreach \(\$configs as \$config\) \{/{flag=1} flag{print} flag && /^\}/{exit}' "$SEED")"
[ -n "$config_loop" ] || fail "could not read the provisioning-config loop"
master_line="$(grep -n 'getMasterPasswordEnabled' <<<"$config_loop" | head -1 | cut -d: -f1)"
wildcard_line="$(grep -n 'getProvisioningDomain' <<<"$config_loop" | head -1 | cut -d: -f1)"
[ -n "$master_line" ] && [ -n "$wildcard_line" ] && [ "$master_line" -lt "$wildcard_line" ] ||
  fail "the master-password guard must reject every matching provisioning config"
grep -Fq 'nextcloud_check_mail_provisioning' "$SEED" ||
  fail "the seeder must validate mail provisioning before applying it"
check_line="$(grep -n 'if ! nextcloud_check_mail_provisioning' "$SEED" | head -1 | cut -d: -f1)"
apply_line="$(grep -n 'nextcloud_occ mail:provisioning:apply' "$SEED" | head -1 | cut -d: -f1)"
[ -n "$check_line" ] && [ -n "$apply_line" ] && [ "$check_line" -lt "$apply_line" ] ||
  fail "the master-password guard must run before mail provisioning apply"
key_block="$(awk '/^mail_key_ready=yes$/{flag=1} flag{print} flag && /^echo "==> Inbuxa mailboxes"/{exit}' "$SEED")"
grep -Eq '^        if ! .*rollout status deployment/nextcloud' <<<"$key_block" ||
  fail "the key rollout must be awaited on every pass, not only after a patch"

echo "    - per-member mailbox password derivation is valid"
