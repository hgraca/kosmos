#!/usr/bin/env bash
# The sites hook rotates the talos_cloud_core role when its password changes, and
# fails closed when the existing Secret cannot be read rather than overwriting it.
set -euo pipefail

fail() {
    echo "SITES SECRETS ROTATION TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the sites database secret rotation"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"

cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$*" in
    *"get secret sites-core-db"*)
        case "${STUB_MODE:-ok}" in
            read-error)
                echo "connection refused" >&2
                exit 1
                ;;
            incomplete)
                case "$*" in
                    *password*) printf '%s' "$(printf old-password | base64 -w0)" ;;
                    *) exit 0 ;;
                esac
                ;;
            ok)
                case "$*" in
                    *password*) printf '%s' "$(printf old-password | base64 -w0)" ;;
                    *database*) printf '%s' "$(printf talos-cloud-core | base64 -w0)" ;;
                    *username*) printf '%s' "$(printf talos_cloud_core | base64 -w0)" ;;
                esac
                ;;
            mail-changed)
                case "$*" in
                    *password*) printf '%s' "$(printf new-password | base64 -w0)" ;;
                    *database*) printf '%s' "$(printf talos-cloud-core | base64 -w0)" ;;
                    *username*) printf '%s' "$(printf talos_cloud_core | base64 -w0)" ;;
                esac
                ;;
        esac
        ;;
    *"get secret sites-mail --ignore-not-found -o name"*)
        printf '%s\n' 'secret/sites-mail'
        ;;
    *"get secret sites-mail"*)
        if [ "${STUB_MODE:-ok}" = "mail-changed" ]; then
            printf '%s' "$(printf old-host | base64 -w0)"
        else
            printf '%s' "$(printf smtp4dev | base64 -w0)"
        fi
        ;;
    *"exec -i statefulset/postgresql"*)
        cat >> "$STUB_SQL"
        ;;
    *"create secret"*)
        printf '%s\n' 'apiVersion: v1' 'kind: Secret'
        ;;
    *"apply -f -"*)
        # kubectl reads stdin; an exiting reader without it can SIGPIPE the
        # writer under `set -o pipefail`.
        cat >/dev/null
        exit 0
        ;;
    *"get deployment sites"*|*"rollout restart"*|*"get secret signup-key"*)
        exit 0
        ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_secrets_env() { # <env> <mode>
    : > "$TESTDIR/log"
    : > "$TESTDIR/sql"
    PATH="$TESTDIR/bin:$PATH" STUB_LOG="$TESTDIR/log" STUB_SQL="$TESTDIR/sql" \
        STUB_MODE="${2:-ok}" TALOS_CLOUD_NAMESPACE=talos-cloud TALOS_CLOUD_ENV="$1" \
        TALOS_CLOUD_CORE_POSTGRESQL_DATABASE=talos-cloud-core \
        TALOS_CLOUD_CORE_POSTGRESQL_USERNAME=talos_cloud_core \
        TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD=new-password \
        bash src/apps/sites/scripts/set-secrets.sh >"$TESTDIR/out" 2>&1
}
run_secrets() {
    run_secrets_env local "${1:-ok}"
}

echo "      - checking a changed password rotates the role and restarts the pod"
run_secrets ok || fail "the changed password should apply: $(cat "$TESTDIR/out")"
grep -Fq "ALTER ROLE talos_cloud_core WITH LOGIN PASSWORD 'new-password'" "$TESTDIR/sql" ||
    fail "the role password must move with the Secret"
grep -Fq 'rollout restart deployment/sites' "$TESTDIR/log" ||
    fail "the sites deployment must restart to read the new Secret"

echo "      - checking a changed mail host restarts the pod without rotating"
run_secrets mail-changed || fail "a changed mail host should apply: $(cat "$TESTDIR/out")"
if [ -s "$TESTDIR/sql" ]; then
    fail "an unchanged password must not rotate the role"
fi
grep -Fq 'rollout restart deployment/sites' "$TESTDIR/log" ||
    fail "the sites deployment must restart to read the new mail host"
grep -Fq 'rollout restart deployment/sites-importer' "$TESTDIR/log" ||
    fail "the sites-importer deployment must restart with the new mail host"

echo "      - checking a Secret read error fails closed before any write"
if run_secrets read-error; then
    fail "a read error must not silently replace the Secret"
fi
if grep -Fq 'create secret generic sites-core-db' "$TESTDIR/log"; then
    fail "no Secret may be written after a failed read"
fi
if [ -s "$TESTDIR/sql" ]; then
    fail "no role rotation may run after a failed read"
fi

echo "      - checking an incomplete Secret fails closed"
if run_secrets incomplete; then
    fail "an incomplete Secret must not be treated as absent"
fi
if grep -Fq 'rollout restart deployment/sites' "$TESTDIR/log"; then
    fail "an incomplete Secret must not reach the restart"
fi

echo "      - checking the Inbuxa environment leaves sites-mail to the seeder"
run_secrets_env staging ok || fail "the staging hook should apply: $(cat "$TESTDIR/out")"
if grep -Fq 'create secret generic sites-mail' "$TESTDIR/log"; then
    fail "the seeder owns sites-mail where Inbuxa runs; set-secrets must not overwrite it"
fi
if grep -Fq 'get secret sites-mail' "$TESTDIR/log"; then
    fail "the seeder-owned sites-mail must not be read or rewritten by set-secrets"
fi

echo "    sites database secret rotation is valid"
