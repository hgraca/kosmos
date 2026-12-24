#!/usr/bin/env bash
# A user added to the realm template must reach a realm that already exists —
# Keycloak imports the template only when it creates the realm, so the seed has
# to reconcile the declared users on every run.

set -euo pipefail

fail() {
  echo "SEED-PLATFORM REALM-USERS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the realm-user reconciliation contract"

SEED="src/scripts/seed-platform.sh"
# The jq render lives in render-realm.sh, which set-config.sh calls: the
# placeholders are injected there, not where the ConfigMap is applied.
RENDER="src/apps/keycloak/scripts/render-realm.sh"
TEMPLATE="src/apps/keycloak/config/realm.json"

for f in "$SEED" "$RENDER" "$TEMPLATE"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the template is the one place a user is declared"
if ! grep -Fq 'keycloak-realm' "$SEED"; then
  fail "the seed must read the rendered realm template from the keycloak-realm ConfigMap"
fi
if ! grep -Fq 'select(.key | endswith(".json"))' "$SEED" ||
    ! grep -Fq 'select(.key | endswith(".json"))' src/apps/keycloak/scripts/provision-client.sh; then
  fail "the realm readers must accept whichever .json key the ConfigMap carries"
fi
if ! grep -Fq 'psql -U postgres -d "${core_db}"' "$SEED"; then
  fail "every core database query, feedback deletion included, must use the configured database"
fi
if ! grep -Fq 'get users -r "${REALM}"' "$SEED"; then
  fail "the seed must look the declared user up in the realm"
fi
if ! grep -Fq 'create users -r "${REALM}"' "$SEED"; then
  fail "the seed must create a declared user the realm does not have yet"
fi
if ! grep -Fq 'set-password' "$SEED"; then
  fail "a user created by the seed needs the password from the template"
fi
# A member's changed password at /account must survive the seeder's run, so an
# existing user's password is never rewritten on the reconcile pass.
if grep -Fq -- '--new-password "$SEED_USER"' "$SEED"; then
  fail "the seed must not rewrite an existing member's password on every pass"
fi
# The admin base is derived from the issuer, so a malformed one must stop the
# seed rather than administer nothing while reporting success.
if ! grep -Fq 'must be a realm issuer' "$SEED"; then
  fail "the seed must refuse an issuer that names no realm"
fi
if ! grep -Fq 'must be an absolute URL' "$SEED"; then
  fail "the seed must refuse an issuer with no scheme"
fi
if ! grep -Fq 'query or fragment' "$SEED"; then
  fail "the seed must refuse an issuer carrying a query"
fi
if out="$(TALOS_CLOUD_ISSUER='ftp://auth.talos-cloud.local/realms/talos-cloud' bash "$SEED" 2>&1)"; then
  fail "the seed must refuse a non-http(s) issuer"
fi
case "$out" in
  *"must be an absolute URL"*) ;;
  *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/a/../realms/talos-cloud' bash "$SEED" 2>&1)"; then
  fail "the seed must refuse dot segments"
fi
case "$out" in
  *"dot segments"*) ;;
  *) fail "the refusal must name the dot-segment rule, got: $out" ;;
esac
if ! grep -Fq 'AUTH_ORIGIN="${ISSUER%/realms/${REALM}}"' "$SEED"; then
  fail "the admin origin must strip only the final realm suffix"
fi
# The imported realm is fixed: an issuer naming another one would make a single
# run target the old realm and the new one.
if ! grep -Fq 'must name the realm ${PLATFORM_NAME:-talos-cloud}' "$SEED"; then
  fail "the seed must refuse an issuer that names another realm"
fi
if out="$(TALOS_CLOUD_ISSUER=https://auth.talos-cloud.local/realms/other bash "$SEED" 2>&1)"; then
  fail "the seed must refuse an issuer naming a realm it does not import"
fi
case "$out" in
  *"must name the realm talos-cloud"*) ;;
  *) fail "the refusal must name the imported realm, got: $out" ;;
esac
# The guard has to run before the first cluster call, or a bad issuer leaves
# partial mutations behind.
guard_line="$(grep -n 'must name the realm ${PLATFORM_NAME:-talos-cloud}' "$SEED" | cut -d: -f1 | sed -n '1p')"
first_call="$(grep -nF '"${KUBECTL[@]}"' "$SEED" | cut -d: -f1 | sed -n '1p')"
if [ -z "$guard_line" ] || [ -z "$first_call" ] || [ "$guard_line" -ge "$first_call" ]; then
  fail "the issuer guard must precede the first cluster call"
fi

echo "      - checking membership goes through the user/groups sub-resource"
if ! grep -Fq 'users/$uid/groups/$gid' "$SEED"; then
  fail "group membership must use the user/groups endpoint — the groups field on a user is read-only"
fi

echo "      - checking the loop never hands its stdin to the pod"
# The helper pipes its script into `bash -s`, so the pod's stdin is the script
# and not the loop's input; the loop itself must go through that helper.
if ! grep -Fq 'raw="$(keycloak_script' "$SEED"; then
  fail "the reconcile loop must call keycloak_script, which owns the pod's stdin"
fi
if ! grep -Fq 'bash -s' "$SEED"; then
  fail "keycloak_script must run the script as 'bash -s' from a pipe"
fi

echo "      - checking every declared person is rendered with its own password"
# A service account is the client's own identity, not a person: it carries no
# password and must not be counted as one the render has to produce.
person_indices="$(jq -r '.users | to_entries[] | select(.value.serviceAccountClientId == null) | .key' "$TEMPLATE")"
declared="$(printf '%s\n' "$person_indices" | grep -c . || true)"
rendered="$(grep -c '\.users\[[0-9]*\]\.credentials\[0\]\.value' "$RENDER" || true)"
if [ "$rendered" -lt "$declared" ]; then
  fail "set-config.sh renders $rendered passwords for $declared declared people"
fi
for i in $person_indices; do
  if ! grep -Fq ".users[$i].username" "$RENDER"; then
    fail "set-config.sh does not render users[$i] — it would reach Keycloak as a placeholder"
  fi
done

echo "    realm-user reconciliation contract is valid"
