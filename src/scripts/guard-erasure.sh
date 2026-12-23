#!/usr/bin/env bash
# Publishes an erasure guard for a protected account removed by the operator,
# and marks it complete once the manual purge has finished.

set -euo pipefail

fail() {
    printf 'ERROR: %s\n' "$1" >&2
    exit 1
}

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
deletion_dir="${DELETION_DIR:-${project_root}/storage/sites/deletions}"
namespace="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
core_db="${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}"
kubectl=(kubectl)
if [ -f "${project_root}/.kube/config" ]; then
    kubectl=(kubectl --kubeconfig "${project_root}/.kube/config")
fi

lock_dir=""
lock_fd=""
lock_pid=""

lock_stop() {
    if [ -n "${lock_pid:-}" ]; then
        if [ -n "${lock_fd:-}" ]; then
            printf "SELECT pg_advisory_unlock(hashtext('talos-cloud:deletion')::bigint);\n\\q\n" \
                >&${lock_fd} 2>/dev/null || true
            exec {lock_fd}>&- 2>/dev/null || true
        fi
        wait "${lock_pid}" 2>/dev/null || true
    fi
    if [ -n "${lock_dir:-}" ]; then
        rm -f "${lock_dir}/fifo" "${lock_dir}/out" "${lock_dir}/err"
        rmdir "${lock_dir}" 2>/dev/null || true
    fi
    lock_fd=""
    lock_pid=""
    lock_dir=""
}

lock_start() {
    local fifo tries
    lock_dir="$(mktemp -d "${TMPDIR:-/tmp}/talos-cloud-guard-lock.XXXXXX")" || return 1
    fifo="${lock_dir}/fifo"
    mkfifo "${fifo}" || { lock_stop; return 1; }
    : >"${lock_dir}/out"
    : >"${lock_dir}/err"
    "${kubectl[@]}" -n "${namespace}" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${core_db}" -v ON_ERROR_STOP=1 -qAt \
        <"${fifo}" >"${lock_dir}/out" 2>"${lock_dir}/err" &
    lock_pid=$!
    exec {lock_fd}<>"${fifo}"
    printf "SELECT pg_advisory_lock(hashtext('talos-cloud:deletion')::bigint);\n\\echo GUARDLOCK\n" >&${lock_fd}
    tries=0
    while ! grep -q '^GUARDLOCK$' "${lock_dir}/out" 2>/dev/null; do
        if ! kill -0 "${lock_pid}" 2>/dev/null || [ "${tries}" -ge 120 ]; then
            lock_stop
            return 1
        fi
        tries=$((tries + 1))
        sleep 0.25 2>/dev/null || sleep 1
    done
    return 0
}

match_owner() { # <file>
    if [ -d "${deletion_dir}" ] &&
        [ "$(stat -c '%u:%g' "$1")" != "$(stat -c '%u:%g' "${deletion_dir}")" ]; then
        chown --reference="${deletion_dir}" "$1" 2>/dev/null ||
            fail "cannot match ${deletion_dir} ownership for the tombstone"
    fi
}

if [ "${1:-}" = purge ]; then
    [ "$#" -ge 2 ] || fail "usage: guard-erasure.sh purge <address>..."
    shift
    table=""
    if ! table="$("${kubectl[@]}" -n "${namespace}" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${core_db}" -tAc \
        "SELECT to_regclass('public.tester_signups') IS NOT NULL" 2>/dev/null)"; then
        fail "could not inspect tester_signups"
    fi
    case "${table}" in
        f) exit 0 ;;
        t) ;;
        *) fail "unexpected tester_signups table state: ${table}" ;;
    esac
    purge_values=""
    for address in "$@"; do
        address="$(printf '%s' "${address}" | tr '[:upper:]' '[:lower:]' |
            sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ "${address}" =~ ^[^[:space:]]+@[^[:space:]]+$ ]] || fail "invalid address: ${address}"
        escaped="${address//\'/\'\'}"
        purge_values="${purge_values:+${purge_values}, }'${escaped}'"
    done
    [ -n "${purge_values}" ] || fail "no addresses to purge"
    if ! "${kubectl[@]}" -n "${namespace}" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${core_db}" -v ON_ERROR_STOP=1 -c \
        "BEGIN; LOCK TABLE tester_signups IN EXCLUSIVE MODE; DELETE FROM tester_signups WHERE lower(email) IN (${purge_values}); COMMIT;" >/dev/null; then
        fail "could not purge tester sign-ups"
    fi
    exit 0
fi

if [ "${1:-}" = complete ]; then
    [ "$#" -eq 2 ] || fail "usage: guard-erasure.sh complete <tombstone-file>"
    file="$2"
    [ -f "${file}" ] || fail "missing protected tombstone: ${file}"
    lock_start || fail "could not acquire the deletion lock"
    trap lock_stop EXIT
    if ! jq -e '.status == "protected"
        and (.slugHash | type == "string" and test("^[0-9a-f]{64}$"))
        and (.loginHash | type == "string" and test("^[0-9a-f]{64}$"))
        and (.emailHashes | type == "array" and length > 0)' "${file}" >/dev/null 2>&1; then
        fail "not a protected tombstone: ${file}"
    fi
    tmp="${file}.$$.tmp"
    if ! jq --argjson at "$(date +%s)" \
        '{status: "deleted", deletedAt: $at, slugHash, loginHash, emailHashes}' \
        "${file}" > "${tmp}" || ! chmod 600 "${tmp}"; then
        rm -f "${tmp}"
        fail "could not write the completed tombstone"
    fi
    match_owner "${tmp}"
    mv "${tmp}" "${file}" || {
        rm -f "${tmp}"
        fail "could not publish the completed tombstone"
    }
    printf '%s\n' "${file}"
    exit 0
fi

[ "$#" -ge 3 ] || fail "usage: guard-erasure.sh <login> <slug> <address>..."
login="$1"
slug="$2"
shift 2

[[ "${login}" =~ ^[^[:space:]/@]+@[^[:space:]/@]+$ ]] || fail "invalid login: ${login}"
[[ "${slug}" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || fail "invalid slug: ${slug}"
[ "${#slug}" -le 58 ] || fail "invalid slug: ${slug}"

sha() {
    printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

slug_hash="$(sha "${slug}")"
login_hash="$(sha "${login}")"
hashes=()
addresses=("${login}" "$@")
for address in "${addresses[@]}"; do
    address="$(printf '%s' "${address}" | tr '[:upper:]' '[:lower:]' |
        sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [ -n "${address}" ] || continue
    [[ "${address}" =~ ^[^[:space:]]+@[^[:space:]]+$ ]] || fail "invalid address: ${address}"
    hash="$(sha "${address}")"
    case " ${hashes[*]:-} " in
        *" ${hash} "*) ;;
        *) hashes+=("${hash}") ;;
    esac
done

mkdir -p "${deletion_dir}" || fail "could not create ${deletion_dir}"
lock_start || fail "could not acquire the deletion lock"
trap lock_stop EXIT
for existing_file in "${deletion_dir}"/*.json; do
    [ -e "${existing_file}" ] || continue
    if ! existing_status="$(jq -r '.status // empty' "${existing_file}" 2>/dev/null)"; then
        fail "unreadable deletion record ${existing_file}; resolve it before publishing a guard"
    fi
    [ "${existing_status}" = pending ] || continue
    existing_slug_hash="$(jq -r '.slugHash // empty' "${existing_file}" 2>/dev/null || true)"
    existing_slug="$(jq -r '.slug // empty' "${existing_file}" 2>/dev/null || true)"
    if [ "${existing_slug_hash}" = "${slug_hash}" ] ||
        { [ -z "${existing_slug_hash}" ] && [ "${existing_slug}" = "${slug}" ]; }; then
        fail "a pending self-service deletion exists for ${slug}; wait for or cancel it first"
    fi
done
request_id="$(openssl rand -hex 8)"
[[ "${request_id}" =~ ^[0-9a-f]{16}$ ]] || fail "could not generate a request id"
file="${deletion_dir}/${slug_hash}.${request_id}.json"
tmp="${file}.$$.tmp"
if ! jq -n --argjson at "$(date +%s)" --arg sh "${slug_hash}" --arg lh "${login_hash}" \
    --argjson hashes "$(printf '%s\n' "${hashes[@]}" | jq -R . | jq -s .)" \
    '{status: "protected", protectedAt: $at, slugHash: $sh, loginHash: $lh, emailHashes: $hashes}' \
    > "${tmp}" || ! chmod 600 "${tmp}"; then
    rm -f "${tmp}"
    fail "could not write the tombstone"
fi
match_owner "${tmp}"

values=""
for hash in "${hashes[@]}"; do
    values="${values:+${values}, }('${hash}', now())"
done
if ! "${kubectl[@]}" -n "${namespace}" exec -i statefulset/postgresql -- \
    psql -U postgres -d "${core_db}" -v ON_ERROR_STOP=1 -c \
    "BEGIN; CREATE TABLE IF NOT EXISTS erasure_guard (email_hash text PRIMARY KEY, created_at timestamptz NOT NULL DEFAULT now()); INSERT INTO erasure_guard (email_hash, created_at) VALUES ${values} ON CONFLICT (email_hash) DO UPDATE SET created_at = now(); COMMIT;" >/dev/null; then
    rm -f "${tmp}"
    fail "could not publish the erasure guard rows"
fi
if ! mv "${tmp}" "${file}"; then
    rm -f "${tmp}"
    fail "could not publish the tombstone"
fi
printf '%s\n' "${file}"
