#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "EURO-OFFICE SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the euro-office secrets contract"

SECRETS="src/apps/euro-office/scripts/set-secrets.sh"
[ -x "$SECRETS" ] || fail "missing or not executable: $SECRETS"

echo "      - checking the database consumer is declared where every consumer is"
consumers_list="$(sed -n 's/^consumers=(\(.*\))$/\1/p' src/apps/postgresql/scripts/bootstrap.sh)"
grep -qw EURO_OFFICE <<<"$consumers_list" ||
  fail "the database is provisioned by the postgresql app; EURO_OFFICE must be in its consumer list"
for var in EURO_OFFICE_POSTGRESQL_DATABASE EURO_OFFICE_POSTGRESQL_USERNAME EURO_OFFICE_POSTGRESQL_PASSWORD; do
  grep -Fq "$var" "$SECRETS" || fail "set-secrets must require $var"
  grep -Fq "$var" .env.dist || fail "$var must be in the template"
done

echo "      - checking the template carries the variables and no real secret"
grep -Fq 'EURO_OFFICE_JWT_SECRET=CHANGE_ME_' .env.dist || fail "the JWT variable belongs in the template, unrevealed"
for var in EURO_OFFICE_POSTGRESQL_DATABASE EURO_OFFICE_POSTGRESQL_USERNAME EURO_OFFICE_POSTGRESQL_PASSWORD; do
  grep -Fq "$var=" .env.dist || fail "$var belongs in the template"
done

echo "      - checking the operator is told where the office is"
grep -Fq 'office.talos-cloud.local' src/scripts/show-credentials.sh ||
  fail "make creds lists every surface; the office is one"

# The script is exercised against a stub kubectl: what matters is what it writes
# and what it refuses, not that the text of the script says so.
TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case " $* " in
  *" get secret "*)
    case " $* " in
      *".data.jwt-secret"*) [ -n "${STUB_STORED_JWT:-}" ] && printf '%s' "$STUB_STORED_JWT" | base64 -w0 ;;
      *".data.db-password"*) [ -n "${STUB_STORED_DB:-}" ] && printf '%s' "$STUB_STORED_DB" | base64 -w0 ;;
      *".data.db-name"*) [ -n "${STUB_STORED_DB_NAME:-}" ] && printf '%s' "$STUB_STORED_DB_NAME" | base64 -w0 ;;
      *".data.db-user"*) [ -n "${STUB_STORED_DB_USER:-}" ] && printf '%s' "$STUB_STORED_DB_USER" | base64 -w0 ;;
    esac
    exit "${STUB_GET_EXIT:-0}"
    ;;
  *" create secret "*)
    for arg in "$@"; do
      case "$arg" in
        --from-literal=*) printf '%s\n' "${arg#--from-literal=}" ;;
      esac
    done
    ;;
  *" get deployment "*)
    exit "${STUB_DEPLOY_EXIT:-1}"
    ;;
  *" exec "*)
    cat >> "$STUB_EXECSQL"
    ;;
  *" apply -f - "*)
    cat >> "$STUB_APPLIED"
    ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_secrets() {
  : > "$TESTDIR/log"
  : > "$TESTDIR/applied"
  : > "$TESTDIR/execsql"
  PATH="$TESTDIR/bin:$PATH" \
    STUB_LOG="$TESTDIR/log" STUB_APPLIED="$TESTDIR/applied" STUB_EXECSQL="$TESTDIR/execsql" \
    TALOS_CLOUD_ENV="${CASE_ENV:-local}" TALOS_CLOUD_NAMESPACE=talos-cloud \
    EURO_OFFICE_POSTGRESQL_DATABASE=eurooffice \
    EURO_OFFICE_POSTGRESQL_USERNAME=eurooffice \
    EURO_OFFICE_POSTGRESQL_PASSWORD="${CASE_DB_PASSWORD:-eurooffice}" \
    EURO_OFFICE_JWT_SECRET="${CASE_JWT:-CHANGE_ME_EURO_OFFICE_JWT_SECRET}" \
    STUB_STORED_JWT="${CASE_STORED_JWT:-}" STUB_GET_EXIT="${CASE_GET_EXIT:-0}" \
    STUB_STORED_DB="${CASE_STORED_DB:-}" STUB_STORED_DB_NAME="${CASE_STORED_DB_NAME:-}" \
    STUB_STORED_DB_USER="${CASE_STORED_DB_USER:-}" \
    STUB_DEPLOY_EXIT="${CASE_DEPLOY_EXIT:-1}" \
    bash "$SECRETS" >"$TESTDIR/out" 2>&1
}

echo "      - checking a short secret is refused before it reaches the cluster"
CASE_JWT="too-short" run_secrets &&
  fail "a short JWT secret must be refused: HS256 rejects it after the apply looked fine" || true
if [ -s "$TESTDIR/applied" ]; then
  fail "a refused secret must not be written to the cluster"
fi

echo "      - checking the template value is never stored"
CASE_JWT="CHANGE_ME_EURO_OFFICE_JWT_SECRET" CASE_STORED_JWT="" run_secrets ||
  fail "the script should generate a secret where none exists"
generated="$(sed -n 's/^jwt-secret=//p' "$TESTDIR/applied")"
[ "${#generated}" -ge 32 ] ||
  fail "the generated secret must be at least 32 characters, got ${#generated}"

echo "      - checking a stored secret is reused, so the two sides keep agreeing"
stored="$(openssl rand -hex 32)"
CASE_JWT="CHANGE_ME_EURO_OFFICE_JWT_SECRET" CASE_STORED_JWT="$stored" run_secrets ||
  fail "a re-apply must keep the stored secret"
kept="$(sed -n 's/^jwt-secret=//p' "$TESTDIR/applied")"
[ "$kept" = "$stored" ] ||
  fail "a re-apply regenerated the JWT secret, which breaks the drive until both restart"

echo "      - checking a rotated secret rolls the pod that reads it"
CASE_JWT="CHANGE_ME_EURO_OFFICE_JWT_SECRET" CASE_STORED_JWT="$stored" CASE_STORED_DB="eurooffice" CASE_STORED_DB_NAME="eurooffice" CASE_STORED_DB_USER="eurooffice" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed with the deployment present"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "an unchanged secret must not restart the document server"
fi
if grep -Fq 'psql' "$TESTDIR/log"; then
  fail "an unchanged credential must not touch the role"
fi
CASE_JWT="$(openssl rand -hex 32)" CASE_STORED_JWT="$stored" CASE_STORED_DB="eurooffice" CASE_STORED_DB_NAME="eurooffice" CASE_STORED_DB_USER="eurooffice" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed on rotation"
grep -Fq 'rollout restart deployment/euro-office' "$TESTDIR/log" ||
  fail "a rotated secret reaches the container only through a new pod"

echo "      - checking a rotated database credential moves the role and the pod together"
CASE_DB_PASSWORD="rotated-password" CASE_STORED_JWT="$stored" CASE_STORED_DB="eurooffice" CASE_STORED_DB_NAME="eurooffice" CASE_STORED_DB_USER="eurooffice" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed on rotation"
grep -Fq 'psql' "$TESTDIR/log" ||
  fail "the role must be altered, or the new password authenticates nowhere"
grep -Fq 'ALTER ROLE eurooffice WITH LOGIN PASSWORD' "$TESTDIR/execsql" ||
  fail "the role's password must follow the Secret's"
grep -Fq 'rollout restart deployment/euro-office' "$TESTDIR/log" ||
  fail "a rotated database password needs a new pod, as the JWT does"

echo "      - checking a changed database name or user also rotates and restarts"
CASE_STORED_JWT="$stored" CASE_STORED_DB="eurooffice" CASE_STORED_DB_NAME="olddb" CASE_STORED_DB_USER="eurooffice" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed when the database name changes"
grep -Fq 'rollout restart deployment/euro-office' "$TESTDIR/log" ||
  fail "DB_NAME is an environment variable: a new name needs a new pod"
CASE_STORED_JWT="$stored" CASE_STORED_DB="eurooffice" CASE_STORED_DB_NAME="eurooffice" CASE_STORED_DB_USER="olduser" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed when the database user changes"
grep -Fq 'rollout restart deployment/euro-office' "$TESTDIR/log" ||
  fail "DB_USER is an environment variable: a new user needs a new pod"

echo "      - checking the first apply creates rather than rotates"
CASE_STORED_JWT="" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed on a fresh cluster"
if grep -Fq 'psql' "$TESTDIR/log"; then
  fail "the database app creates the role on a fresh cluster; nothing to rotate yet"
fi

echo "      - checking an unreadable Secret is an error, not a reason to generate one"
CASE_JWT="CHANGE_ME_EURO_OFFICE_JWT_SECRET" CASE_GET_EXIT=1 run_secrets &&
  fail "a failed read must stop the script rather than mint a divergent secret" || true
if [ -s "$TESTDIR/applied" ]; then
  fail "an unreadable Secret must not be overwritten with a new value"
fi

echo "      - checking the template database password is refused outside local"
CASE_DB_PASSWORD="CHANGE_ME_EURO_OFFICE_POSTGRESQL_PASSWORD" CASE_ENV=staging CASE_JWT="CHANGE_ME_X" run_secrets &&
  fail "a shared instance must refuse the template database password" || true
CASE_DB_PASSWORD="CHANGE_ME_EURO_OFFICE_POSTGRESQL_PASSWORD" CASE_ENV=local CASE_JWT="CHANGE_ME_X" run_secrets ||
  fail "local accepts the placeholder, which is the value the database app provisions"
# One spelling, two consumers: whatever is in .env is what the role is created
# with, so rewriting it here would leave the pod unable to authenticate.
local_password="$(sed -n 's/^db-password=//p' "$TESTDIR/applied")"
[ "$local_password" = "CHANGE_ME_EURO_OFFICE_POSTGRESQL_PASSWORD" ] ||
  fail "the password must reach the Secret exactly as .env holds it, got '${local_password}'"

echo "    - the euro-office secrets contract is valid"
