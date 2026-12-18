#!/usr/bin/env bash
# Erasure completeness: tester rows are purged by the executor, request files
# are minimised, and the protected-account operator procedure is recorded.

set -euo pipefail

fail() {
  echo "ERASURE COMPLETENESS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating erasure completeness"

SEED="src/scripts/seed-platform.sh"
README="src/apps/seeder/README.md"

for f in "$SEED" "$README"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the executor purges tester sign-ups for login and email"
grep -Fq 'tester_delete_signups()' "$SEED" || fail "missing tester_delete_signups"
grep -Fq 'DELETE FROM tester_signups WHERE email IN' "$SEED" ||
  fail "the executor must delete tester rows for both addresses"
grep -Fq 'SELECT email FROM user_entity WHERE username' "$SEED" ||
  fail "the executor must read the recovery email before Keycloak deletion"
grep -Fq 'tester_delete_signups "${deletion_login}"' "$SEED" ||
  fail "the deletion pass must call tester_delete_signups"
line_t=$(grep -n 'tester_delete_signups "${deletion_login}"' "$SEED" | head -1 | cut -d: -f1)
line_k=$(grep -n 'keycloak_delete_user "${deletion_login}"' "$SEED" | head -1 | cut -d: -f1)
[ "$line_t" -lt "$line_k" ] ||
  fail "tester deletion must run before the Keycloak user is removed"

echo "      - checking sign-up request minimisation keeps only status metadata"
grep -Fq 'del(.secret, .name, .email, .recovery, .termsVersion, .termsAt)' "$SEED" ||
  fail "the request file must drop personal fields after creation"

echo "      - checking the protected-account operator procedure is documented"
grep -Fq '## Operator deletion for protected accounts' "$README" ||
  fail "seeder README must document the operator deletion procedure"
grep -Fq 'tester_signups' "$README" ||
  fail "the operator procedure must cover tester sign-up rows"
grep -Fq '30-day prune' "$README" ||
  fail "the operator procedure must state the backup retention window"

echo "    erasure completeness contract is valid"
