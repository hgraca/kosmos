#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "POSTGRESQL ROLE ROTATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the role rotation helper"

ROTATE="src/apps/postgresql/scripts/set-role-password.sh"
[ -x "$ROTATE" ] || fail "missing or not executable: $ROTATE"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
cat >> "$STUB_SQL"
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_rotate() {
  : > "$TESTDIR/log"
  : > "$TESTDIR/sql"
  PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" STUB_SQL="$TESTDIR/sql" \
    TALOS_CLOUD_NAMESPACE=talos-cloud bash "$ROTATE" "$@" >"$TESTDIR/out" 2>&1
}

echo "      - checking the arguments are required and named"
run_rotate eurooffice eurooffice && fail "a missing password must be refused" || true
if [ -s "$TESTDIR/log" ]; then
  fail "nothing may reach the cluster without all three arguments"
fi

echo "      - checking identifiers never reach the SQL unchecked"
run_rotate 'eurooffice; DROP TABLE x' eurooffice secret && fail "an invalid identifier must be refused" || true
run_rotate eurooffice 'euro office' secret && fail "a space in an identifier must be refused" || true
if [ -s "$TESTDIR/log" ]; then
  fail "an invalid identifier must be refused before the cluster is touched"
fi

echo "      - checking the role is created or altered, idempotently"
run_rotate eurooffice eurooffice "new'password" || fail "the helper should succeed against the stub"
grep -Fq -- '-n talos-cloud exec -i statefulset/postgresql -- psql -U postgres -d postgres -v ON_ERROR_STOP=1' "$TESTDIR/log" ||
  fail "the helper runs psql in the postgresql pod with errors fatal"
grep -Fq "ALTER ROLE eurooffice WITH LOGIN PASSWORD 'new''password'" "$TESTDIR/sql" ||
  fail "an existing role's password must be altered, with the quote escaped"
grep -Fq "CREATE ROLE eurooffice LOGIN PASSWORD 'new''password'" "$TESTDIR/sql" ||
  fail "a missing role must still be created"
grep -Fq "format('CREATE DATABASE %I OWNER %I', 'eurooffice', 'eurooffice')" "$TESTDIR/sql" ||
  fail "a database that does not exist yet is created beside the role"
grep -Fq 'ALTER DATABASE "eurooffice" OWNER TO eurooffice' "$TESTDIR/sql" ||
  fail "a database that already existed must change hands with the role"

echo "      - checking a hyphenated database name is quoted"
run_rotate talos-cloud-core talos_cloud_core secret || fail "talos-cloud-core must be a valid database"
grep -Fq 'ALTER DATABASE "talos-cloud-core" OWNER TO talos_cloud_core' "$TESTDIR/sql" ||
  fail "a hyphenated database name must reach ALTER DATABASE quoted"
run_rotate talos-cloud-core 'talos-cloud-core' secret && fail "a hyphenated role is still refused" || true
grep -Fq "invalid SQL identifier: 'talos-cloud-core'" "$TESTDIR/out" ||
  fail "the hyphenated role must be refused by the identifier guard"

echo "    - the role rotation helper is valid"
