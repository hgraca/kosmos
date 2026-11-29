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
TEMPLATE="src/apps/keycloak/config/kosmos-realm.json"

for f in "$SEED" "$RENDER" "$TEMPLATE"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the template is the one place a user is declared"
if ! grep -Fq 'keycloak-realm' "$SEED"; then
  fail "the seed must read the rendered realm template from the keycloak-realm ConfigMap"
fi
if ! grep -Fq 'get users -r kosmos' "$SEED"; then
  fail "the seed must look the declared user up in the realm"
fi
if ! grep -Fq 'create users -r kosmos' "$SEED"; then
  fail "the seed must create a declared user the realm does not have yet"
fi
if ! grep -Fq 'set-password' "$SEED"; then
  fail "a user created by the seed needs the password from the template"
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
