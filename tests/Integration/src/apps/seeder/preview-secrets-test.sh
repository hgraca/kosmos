#!/usr/bin/env bash
# A preview is a namespace nobody watches for as long as someone is looking at a
# branch. It must not carry a credential it never uses.

set -euo pipefail

fail() {
  echo "SEEDER PREVIEW SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating what a branch instance is given"

QA="src/scripts/qa-branch.sh"
RENDER="src/scripts/qa-render.sh"

for f in "$QA" "$RENDER"; do
  [ -f "$f" ] || fail "missing $f"
done
bash -n "$QA" || fail "$QA does not parse"
bash -n "$RENDER" || fail "$RENDER does not parse"

echo "      - checking a preview takes no credential it cannot use"
# signup-key seals a queued sign-up, and a preview offers none: SIGNUP_ON requires
# PLATFORM_REF to be HEAD and a preview serves its own ref.
if grep -Eq '^copy_object secret signup-key' "$QA"; then
  fail "a preview must not receive signup-key: it serves no sign-up"
fi
# sites-sessions is the realm-admin credential.
if grep -Eq '^copy_object secret sites-sessions' "$QA"; then
  fail "a preview must not receive the realm-admin credential"
fi

echo "      - checking the session service is not deployed there"
# The service reads its secret non-optionally, so copying nothing and deploying it
# would leave a pod that never starts.
if ! grep -Fq 'sessions.yaml) continue' "$QA"; then
  fail "a preview must skip sessions.yaml, since it is given no credential for it"
fi

echo "      - checking the app scripts cannot mint the key back"
# set-secrets creates `signup-key` in whatever namespace it runs against when
# sign-up is on, so removing the copy is not enough.
if ! grep -Fq 'SIGNUP_ENABLED=false' src/scripts/qa-branch.sh; then
  fail "a preview must disable sign-up before running the app scripts, or signup-key reappears"
fi

echo "      - checking what a preview does still need"
for needed in 'copy_object configmap mkcert-ca' 'copy_object secret decap-oauth'; do
  if ! grep -Fq "$needed" "$QA"; then
    fail "a preview still needs: $needed"
  fi
done

echo "      - checking the portfolio the seeder keeps is written down"
if ! grep -Fq 'namespace-wide, on purpose' src/apps/seeder/README.md; then
  fail "the seeder's wide secret grant must be recorded with its reason"
fi

echo "    - a branch instance is given only what it uses"
