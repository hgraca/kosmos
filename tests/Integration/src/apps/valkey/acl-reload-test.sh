#!/usr/bin/env bash
# The ACL is compared before reloading: an apply that changed nothing must not
# restart the cache under every consumer, and a changed ACL must restart it.

set -euo pipefail

fail() {
  echo "VALKEY ACL RELOAD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the valkey ACL reload decision"

SECRETS="src/apps/valkey/scripts/set-secrets.sh"
[ -x "$SECRETS" ] || fail "missing or not executable: $SECRETS"

EXPECTED_ACL='user default off
user admin on >adminpw ~* &* +@all
user nextcloud on >nextcloudpw ~nextcloud* ~PHPREDIS_SESSION:* &* +@all -@admin -@dangerous -flushall -flushdb -swapdb'

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case " $* " in
  *" get secret "*)
    printf '%s' "$STUB_STORED_ACL" | base64 -w0
    ;;
  *" create secret "*)
    for arg in "$@"; do
      case "$arg" in
        --from-literal=users.acl=*) printf '%s' "${arg#--from-literal=users.acl=}" > "$STUB_APPLIED" ;;
      esac
    done
    ;;
  *" get deployment "*) exit 0 ;;
  *" rollout restart "*) exit 0 ;;
  *" rollout status "*) exit 0 ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_secrets() {
  : > "$TESTDIR/log"
  : > "$TESTDIR/applied"
  env -i PATH="$TESTDIR/bin:/usr/bin:/bin" \
    STUB_LOG="$TESTDIR/log" STUB_APPLIED="$TESTDIR/applied" \
    TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV=local \
    VALKEY_ADMIN_PASSWORD=adminpw \
    NEXTCLOUD_VALKEY_PASSWORD=nextcloudpw \
    NEXTCLOUD_VALKEY_PREFIX=nextcloud \
    NEXTCLOUD_VALKEY_KEY_PATTERNS='PHPREDIS_SESSION:*' \
    STUB_STORED_ACL="${CASE_STORED_ACL:-}" \
    bash "$SECRETS" >"$TESTDIR/out" 2>&1
}

echo "      - checking an unchanged ACL does not restart the cache"
CASE_STORED_ACL="$EXPECTED_ACL"$'\n' run_secrets ||
  fail "the script should succeed with an unchanged stored ACL"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "an unchanged ACL must not restart valkey: the read must strip the trailing newline"
fi
[ "$(cat "$TESTDIR/applied")" = "$EXPECTED_ACL" ] ||
  fail "the script must still write the ACL it built"

echo "      - checking a changed ACL restarts the cache and waits for it"
CASE_STORED_ACL=$'user default off\n' run_secrets ||
  fail "the script should succeed with a changed stored ACL"
grep -Fq 'rollout restart deployment/valkey' "$TESTDIR/log" ||
  fail "a changed ACL only takes effect on a restart"
grep -Fq 'rollout status deployment/valkey' "$TESTDIR/log" ||
  fail "the apply must wait for the restart to land"

echo "    - the valkey ACL reload decision is valid"
