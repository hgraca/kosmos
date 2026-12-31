#!/usr/bin/env bash
# Restores a backup written by `backup.sh`.
#
#   restore.sh --verify <dir|s3://bucket/prefix/stamp/>
#                               restore the dump into a scratch database and check
#                               it, touching nothing that is running
#   restore.sh --all <dir|s3://bucket/prefix/stamp/>
#                               the real thing: fence the writers, restore the
#                               data (and the objects/<bucket>/ sets), bring the
#                               platform back on it
#
# An s3:// source is downloaded with the environment's S3 key
# (AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY) into a temporary directory first.
#
# `--verify` exists because a restore that has never been exercised is a hope.
# Running it after every backup is the cheap habit; `--all` is the one you use
# when the cluster is already lost.
#
# One run at a time: a restore takes the same Lease a backup takes, before its
# first cluster read, so the two never fence each other's work.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

fail() {
    printf 'FATAL: %s\n' "$1" >&2
    exit 1
}

# In-cluster (the restore Job) the ServiceAccount's token is the credential and
# there is no kubeconfig file; TALOS_CLOUD_KUBECONFIG names another cluster
# explicitly (a remote restore from the workstation); otherwise it is the
# checkout's. An ambient KUBECONFIG is ignored on purpose: it can belong to
# another project, and this run is destructive.
if [ -n "${KUBERNETES_SERVICE_HOST:-}" ]; then
    # In-cluster: the ServiceAccount, whatever KUBECONFIG the pod env carries.
    KUBECTL=(env -u KUBECONFIG kubectl)
elif [ -n "${TALOS_CLOUD_KUBECONFIG:-}" ]; then
    KUBECTL=(kubectl --kubeconfig "${TALOS_CLOUD_KUBECONFIG}")
else
    [ -f .kube/config ] || fail "no .kube/config — run this from a checkout, not a worktree without one"
    KUBECTL=(kubectl --kubeconfig ".kube/config")
fi

# shellcheck source=src/scripts/object-backup.sh
. src/scripts/object-backup.sh

MODE="${1:-}"
SOURCE="${2:-}"
case "$MODE" in
    --verify | --all) ;;
    *) fail "usage: restore.sh <--verify|--all> <backup-dir|s3://bucket/prefix/stamp/>" ;;
esac
# shellcheck source=src/scripts/lease-lock.sh
. src/scripts/lease-lock.sh
# shellcheck source=src/scripts/drive-fence.sh
. src/scripts/drive-fence.sh
# shellcheck source=src/scripts/garage-store.sh
. src/scripts/garage-store.sh
# shellcheck source=src/scripts/s3-gateway-store.sh
. src/scripts/s3-gateway-store.sh
# shellcheck source=src/scripts/gitops-sync.sh
. src/scripts/gitops-sync.sh

# The lock comes before the snapshot is staged: a retention prune or a delete
# must not take the s3:// source apart while it is being read.
printf '==> Taking the backup lock\n'
LEASE_NAME=platform-lock
LEASE_LABEL=restore
LEASE_SECONDS="${BACKUP_LOCK_SECONDS:-900}"
if [ -n "${KUBERNETES_SERVICE_HOST:-}" ]; then
    LEASE_WAIT_SECONDS="${BACKUP_LOCK_WAIT_SECONDS:-0}"
else
    LEASE_WAIT_SECONDS="${BACKUP_LOCK_WAIT_SECONDS:-900}"
fi
lease_lock_init
lease_lock_acquire ||
    fail "another backup or restore holds the backup lock; nothing was verified or restored"

# A snapshot can be a local directory or its place in the backups bucket: an
# s3:// source is downloaded first, so every step below sees the same directory.
SOURCE_ARG="${SOURCE}"
SOURCE_FETCHED=""
case "$SOURCE" in
    s3://*)
        if [ -z "${AWS_ACCESS_KEY_ID:-}" ] || [ -z "${AWS_SECRET_ACCESS_KEY:-}" ]; then
            lease_lock_cleanup
            fail "an s3:// source needs AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY in the environment"
        fi
        SOURCE_FETCHED="$(mktemp -d)"
        object_source_fetch "$SOURCE" "$SOURCE_FETCHED" || {
            object_source_cleanup
            lease_lock_cleanup
            fail "could not download the snapshot from ${SOURCE}"
        }
        SOURCE="${SOURCE_FETCHED}"
        ;;
    *)
        [ -d "$SOURCE" ] || { lease_lock_cleanup; fail "no such backup directory: $SOURCE"; }
        ;;
esac
[ -s "$SOURCE/postgres.dump" ] || {
    object_source_cleanup
    lease_lock_cleanup
    fail "the backup has no postgres.dump"
}
SOURCE="$(cd "$SOURCE" && pwd)"

psql_sql() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec statefulset/postgresql -- \
        psql -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"
}

# The dump is copied into the pod and read with `-f`: piping a megabyte into
# `kubectl exec -i` hangs once psql stops reading, and a restore that hangs is
# indistinguishable from one that is working.
stage_file() { # <local-file> <pod-path>
    local src="$1" dst="$2" pod
    pod="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
        -l app.kubernetes.io/name=postgresql -o jsonpath='{.items[0].metadata.name}')"
    [ -n "$pod" ] || fail "no postgres pod to copy into"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" cp "$src" "${pod}:${dst}" >/dev/null ||
        fail "could not copy ${src} into the pod"
}

stage_dump() {
    # `kubectl cp` takes a pod, not a workload: the StatefulSet's pod is named for
    # its ordinal, which is stable, but it is looked up rather than assumed.
    local pod staged
    pod="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
        -l app.kubernetes.io/name=postgresql -o jsonpath='{.items[0].metadata.name}')"
    [ -n "$pod" ] || fail "no postgres pod to copy the dump into"
    # `pg_dumpall --clean` emits `DROP ROLE postgres`, and a session cannot drop
    # itself: with ON_ERROR_STOP the whole restore would stop on the first line
    # that touches the superuser it is connected as. Everything else in the
    # role section comes back.
    staged="$(mktemp)"
    grep -vE '^(DROP ROLE (IF EXISTS )?postgres;|CREATE ROLE postgres;)' \
        "$SOURCE/postgres.dump" >"$staged" ||
        fail "could not read the dump"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" cp "$staged" \
        "${pod}:/tmp/restore.dump" >/dev/null || fail "could not copy the dump into the pod"
    rm -f "$staged"
}

if [ "$MODE" = "--verify" ]; then
    SCRATCH_DIR=""
    cleanup_verify() {
        if [ -n "${SCRATCH_DIR}" ]; then rm -rf "${SCRATCH_DIR}"; fi
        object_source_cleanup
        lease_lock_cleanup
    }
    trap cleanup_verify EXIT
    # A verification creates and drops databases on the server a restore is
    # about to replace: it runs under the same lock, taken before the source
    # was staged.
    if ! object_validate_inventory "${SOURCE_ARG}" "$SOURCE/objects-inventory.json" "$SOURCE/MANIFEST" "$SOURCE/s3-gateway-state.tar"; then
        lease_lock_cleanup
        object_source_cleanup
        fail "the snapshot's object data is incomplete; nothing was verified"
    fi
    # Each database in a `pg_dumpall` is its own `\connect` section, and the
    # sections collide if loaded into one database: two of them define a
    # `federated_user`. Every database therefore gets its own scratch copy, which
    # is what a real restore does too.
    printf '==> Restoring each database into a scratch copy\n'
    SCRATCH_DIR="$(mktemp -d)"

    # pg_dumpall 17 names a database that needs quoting through a conninfo string:
    # `\connect -reuse-previous=on "dbname='talos-cloud-core'"`. Only names this platform
    # creates are parsed: quotes are stripped, not decoded.
    CONNECT_DB_FN='
        function connect_db(line,   rest) {
            rest = line
            sub(/^\\connect /, "", rest)
            if (rest ~ /dbname=/) {
                sub(/^.*dbname=/, "", rest)
                gsub(/[\047"]/, "", rest)
                return rest
            }
            gsub(/"/, "", rest)
            return rest
        }'
    databases="$(awk "$CONNECT_DB_FN"'
        /^\\connect / { print connect_db($0) }
    ' "$SOURCE/postgres.dump" | sort -u | grep -vx template1 || true)"
    [ -n "$databases" ] || fail "the dump names no database to restore"

    restored=0
    tables_total=0
    while IFS= read -r db; do
        [ -n "$db" ] || continue
        scratch="${db}_restore_check"
        # The per-database section is cut here, on the host: filtering inside
        # `kubectl exec` puts three levels of quoting between the pattern and awk,
        # and the first version of this silently matched nothing.
        awk -v want="$db" "$CONNECT_DB_FN"'
            /^\\connect / { cur = connect_db($0); next }
            cur != want { next }
            /^(CREATE|DROP|ALTER) (DATABASE|ROLE)/ { next }
            { print }
        ' "$SOURCE/postgres.dump" >"$SCRATCH_DIR/${db}.sql"
        [ -s "$SCRATCH_DIR/${db}.sql" ] || fail "the ${db} section of the dump is empty"

        psql_sql -c "DROP DATABASE IF EXISTS \"${scratch}\"" >/dev/null
        psql_sql -c "CREATE DATABASE \"${scratch}\"" >/dev/null
        stage_file "$SCRATCH_DIR/${db}.sql" /tmp/restore-section.sql
        if ! "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec statefulset/postgresql -- \
            psql -U postgres -d "${scratch}" -v ON_ERROR_STOP=1 -q -f /tmp/restore-section.sql \
            >/dev/null 2>&1; then
            psql_sql -c "DROP DATABASE IF EXISTS \"${scratch}\"" >/dev/null || true
            fail "the ${db} section does not restore into a fresh database"
        fi
        tables="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec statefulset/postgresql -- \
            psql -U postgres -d "${scratch}" -tAc \
            "select count(*) from information_schema.tables where table_schema = 'public'" |
            tr -d '[:space:]')"
        psql_sql -c "DROP DATABASE IF EXISTS \"${scratch}\"" >/dev/null
        printf '    %-12s %s tables\n' "$db" "${tables:-0}"
        restored=$((restored + 1))
        tables_total=$((tables_total + ${tables:-0}))
    done <<<"$databases"

    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec statefulset/postgresql -- \
        rm -f /tmp/restore-section.sql >/dev/null 2>&1 || true
    [ "$tables_total" -gt 0 ] || fail "the dump restored no tables at all"
    printf 'Verified: %s database(s), %s tables, each into a scratch copy and dropped.\n' \
        "$restored" "$tables_total"
    lease_lock_cleanup
    trap - EXIT
    object_source_cleanup
    exit 0
fi

# ── the real restore ─────────────────────────────────────────────────────────
# Read-only preflight: the object data the inventory records is in the snapshot,
# or nothing is touched. Checked before any writer is stopped.
where_inventory="$SOURCE/objects-inventory.json"
where_manifest="$SOURCE/MANIFEST"
where_state="$SOURCE/s3-gateway-state.tar"
if ! object_validate_inventory "${SOURCE_ARG}" "${where_inventory}" "${where_manifest}" "${where_state}"; then
    # Nothing has been touched: give the lock back before leaving.
    lease_lock_cleanup
    object_source_cleanup
    fail "the snapshot's object data is incomplete; nothing was restored"
fi

printf '==> Stopping the writers\n'
wait_drive_pods_ready() { # <why>
    local waited=0
    until "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=condition=Ready pod \
        -l app.kubernetes.io/name=nextcloud --timeout=10s >/dev/null 2>&1; do
        [ "${waited}" -lt 300 ] || fail "$1 never became ready"
        sleep 3
        waited=$((waited + 3))
    done
}

# A CronJob has no replicas to scale: `scale` against it answers "not scalable"
# and the seeder keeps reconciling the realm into the database every minute.
suspend_seeder() {
    local err was_suspended
    if err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get cronjob seeder 2>&1 >/dev/null)"; then
        # What it was before decides what "putting it back" means: a seeder
        # somebody had already suspended stays suspended.
        was_suspended="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get cronjob seeder \
            -o jsonpath='{.spec.suspend}' 2>/dev/null)" ||
            fail "could not read the seeder's state; refusing to restore under it"
        SEEDER_SUSPENDED=yes
        if [ "${was_suspended}" = true ]; then SEEDER_WAS_SUSPENDED=yes; fi
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch cronjob/seeder --type merge \
            -p '{"spec":{"suspend":true}}' >/dev/null ||
            fail "could not suspend the seeder; it would keep writing to the database"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod -l app.kubernetes.io/name=seeder \
            --ignore-not-found >/dev/null ||
            fail "could not stop the running seeder; it would keep writing to the database"
        # Suspending stops the next run; a pod already running still writes, and
        # its delete is asynchronous.
        if ! seeder_pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
            -l app.kubernetes.io/name=seeder -o name 2>/dev/null)"; then
            fail "could not ask whether a seeder is running; refusing to restore under it"
        fi
        if [ -n "${seeder_pods}" ]; then
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
                -l app.kubernetes.io/name=seeder \
                --field-selector=status.phase!=Succeeded,status.phase!=Failed \
                --timeout=120s >/dev/null ||
                fail "the running seeder did not stop; it would keep writing to the database"
        fi
        return 0
    fi
    case "${err}" in
    *"not found"* | *NotFound*) ;;
    *) fail "could not ask for the seeder CronJob; refusing to restore under it" ;;
    esac
}
resume_seeder() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch cronjob/seeder --type merge \
        -p '{"spec":{"suspend":false}}' >/dev/null 2>&1
}

# One trap for the whole stopped phase: a helper that survives a failure keeps
# its ReadWriteOnce claim, and a writer that survives it would write into a
# half-restored volume. It is installed here, not inside the drive's block, so a
# backup taken before the drive existed is covered too.
cleanup_restore_helpers() {
    if [ "${LEASE_LOST}" = yes ]; then
        # Another run holds the platform now: what this one stopped and fenced is
        # that run's to keep or clear. Its own helper pods still go, by name.
        if [ "${restore_written:-0}" -eq 0 ]; then
            printf 'The restore lease was lost to another run before any data was written.\n' >&2
            printf 'The writers this run stopped stay stopped.\n' >&2
        else
            printf 'The restore lease was lost to another run after the data was written.\n' >&2
            printf 'Writers this run had already restarted serve the restored data.\n' >&2
        fi
        printf 'Its fences stay as they are for whoever holds the platform now.\n' >&2
        gitops_sync_held_note
        held="$(drive_fence_held)"
        for helper in "forgejo-restore-${HELPER_SUFFIX}" "nextcloud-restore-${HELPER_SUFFIX}" "garage-restore-${HELPER_SUFFIX}" "s3-gateway-restore-${HELPER_SUFFIX}" "sites-audit-restore-${HELPER_SUFFIX}"; do
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod "${helper}" --ignore-not-found >/dev/null 2>&1 || true
            if [ -n "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod "${helper}" -o name --ignore-not-found 2>/dev/null)" ]; then
                "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete "pod/${helper}" \
                    --timeout=120s >/dev/null 2>&1 || true
            fi
        done
        if [ -n "${held}" ]; then
            lease_lock_cleanup hold "lease lost: ${held}"
        else
            lease_lock_cleanup
        fi
        return 0
    fi
    # The helpers hold ReadWriteOnce claims, and each run owns its own names: they
    # go whether or not this run still holds the lock.
    for helper in "forgejo-restore-${HELPER_SUFFIX}" "nextcloud-restore-${HELPER_SUFFIX}" "garage-restore-${HELPER_SUFFIX}" "s3-gateway-restore-${HELPER_SUFFIX}" "sites-audit-restore-${HELPER_SUFFIX}"; do
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod "${helper}" --ignore-not-found >/dev/null 2>&1 || true
        helper_pods=""
        if ! helper_pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod "${helper}" -o name --ignore-not-found 2>/dev/null)"; then
            LEASE_HOLD=yes
            HOLD_REASON="${HOLD_REASON:-helper pods}"
            continue
        fi
        if [ -n "${helper_pods}" ]; then
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete "pod/${helper}" \
                --timeout=120s >/dev/null 2>&1 || {
                LEASE_HOLD=yes
                HOLD_REASON="${HOLD_REASON:-helper pods}"
            }
        fi
    done
    # Before anything has been written, a failure leaves the cluster exactly as
    # it was, so the writers go back up. After it, they stay down on purpose: a
    # drive started on restored files beside the old database (or the reverse)
    # mutates a state nobody meant to create — the operator decides from there.
    if [ "${restore_written:-0}" -eq 0 ]; then
        # The fences come down first: a writer started beside a database that is
        # still closed serves errors, and the reopen is the one that can fail.
        drive_fence_down best-effort
        held="$(drive_fence_held)"
        reason="${held}"
        if [ -z "${reason}" ]; then reason="${HOLD_REASON}"; fi
        if [ -n "${reason}" ]; then
            printf 'The fences could not all be released (%s): the writers stay stopped.\n' "${reason}" >&2
            # The next run would start beside a fence this one still holds: the
            # lock is left to expire, and the fence is recorded on it.
            LEASE_HOLD=yes
            HOLD_REASON="${reason}"
        else
            if [ "${WRITERS_STOPPED}" = yes ]; then
                for entry in ${WRITER_REPLICAS}; do
                    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale "${entry%%=*}" \
                        --replicas="${entry##*=}" >/dev/null 2>&1 || true
                done
            fi
            # The drive itself is the fence's to start, and the seeder goes back
            # only if this run suspended a running one — even when the failure
            # came before any writer was stopped.
            if [ "${SEEDER_SUSPENDED}" = yes ] && [ "${SEEDER_WAS_SUSPENDED}" = no ]; then
                if ! resume_seeder; then
                    printf 'WARN: the seeder is still suspended\n' >&2
                    LEASE_HOLD=yes
                    HOLD_REASON="${HOLD_REASON:-seeder suspended}"
                fi
            fi
        fi
    else
        printf 'The restore failed after data was written: the writers stay stopped.\n' >&2
        printf 'Nothing has been served from a half-restored state; fix and re-run restore.sh.\n' >&2
        # Every writer goes, including one this run had already restarted: the
        # state it advertises is "nothing serves", and no writer may survive it.
        # Garage may already have had its stop record cleared when it came back,
        # so record the scale it is being stopped from before it goes: a failed
        # restore must leave the next run able to start it again. Without that
        # durable record Garage is left alone rather than parked unrecoverable.
        garage_stop_safe=yes
        if [ "$garage_deployed" -eq 1 ] && [ "${GARAGE_FOUND_REPLICAS:-0}" -gt 0 ]; then
            if ! garage_stop_record_set "${GARAGE_FOUND_REPLICAS}"; then
                garage_stop_safe=no
                printf 'WARN: could not record Garage scale; leaving it running so the next run can recover it\n' >&2
                LEASE_HOLD=yes
                HOLD_REASON="${HOLD_REASON:-Garage stop unrecorded}"
            fi
        fi
        gateway_saved=""
        for entry in ${WRITER_REPLICAS}; do
            if [ "${entry%%=*}" = "deployment/s3-gateway" ]; then gateway_saved="${entry##*=}"; fi
        done
        gateway_stop_safe=yes
        if [ "$gateway_deployed" -eq 1 ] && [ -n "${gateway_saved}" ] && [ "${gateway_saved}" != 0 ]; then
            if ! s3_gateway_stop_record_set "${gateway_saved}"; then
                gateway_stop_safe=no
                printf 'WARN: could not record S3 gateway scale; leaving it running so the next run can recover it\n' >&2
                LEASE_HOLD=yes
                HOLD_REASON="${HOLD_REASON:-S3 gateway stop unrecorded}"
            fi
        fi
        inbuxa_stop_safe=yes
        if [ "${inbuxa_deployed:-0}" -eq 1 ]; then
            inbuxa_saved=""
            for entry in ${WRITER_REPLICAS}; do
                if [ "${entry%%=*}" = "deployment/inbuxa" ]; then inbuxa_saved="${entry##*=}"; fi
            done
            if [ -n "${inbuxa_saved}" ] && [ "${inbuxa_saved}" != 0 ]; then
                inbuxa_record="$(jq -nc --arg k "talos-cloud.local/inbuxa-stopped-scale" --arg v "${inbuxa_saved}" \
                    '{metadata:{annotations:{($k):$v}}}')"
                if ! "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment/inbuxa \
                    --type merge -p "${inbuxa_record}" >/dev/null 2>&1; then
                    # Without its scale recorded, a stopped Inbuxa could not be
                    # brought back by the next run: leave it running instead.
                    inbuxa_stop_safe=no
                    printf 'WARN: could not record Inbuxa scale; leaving it running so the next run can recover it\n' >&2
                    LEASE_HOLD=yes
                    HOLD_REASON="${HOLD_REASON:-Inbuxa stop unrecorded}"
                fi
            fi
        fi
        for workload in deployment/keycloak deployment/forgejo deployment/nextcloud \
            deployment/sites deployment/sites-sync deployment/sites-sessions \
            deployment/sites-storage deployment/sites-importer deployment/garage-webui \
            statefulset/garage deployment/s3-gateway deployment/inbuxa \
            deployment/euro-office; do
            if [ "${workload}" = "statefulset/garage" ] && [ "${garage_stop_safe}" = no ]; then
                continue
            fi
            if [ "${workload}" = "deployment/s3-gateway" ] && [ "${gateway_stop_safe:-yes}" = no ]; then
                continue
            fi
            if [ "${workload}" = "deployment/inbuxa" ] && [ "${inbuxa_stop_safe:-yes}" = no ]; then
                continue
            fi
            if [ "${workload}" = "deployment/euro-office" ] && [ "${euro_office_deployed:-0}" -eq 0 ]; then
                continue
            fi
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale "$workload" --replicas=0 >/dev/null 2>&1 || true
        done
        # Scaling is asynchronous: a terminating pod keeps writing until it goes,
        # and the lock must not pass to the next run before then.
        for writer in nextcloud forgejo keycloak sites sites-sync sites-sessions \
            sites-storage sites-importer garage-webui garage s3-gateway inbuxa euro-office; do
            if [ "${writer}" = "garage" ] && [ "${garage_stop_safe:-yes}" = no ]; then
                continue
            fi
            if [ "${writer}" = "s3-gateway" ] && [ "${gateway_stop_safe:-yes}" = no ]; then
                continue
            fi
            if [ "${writer}" = "inbuxa" ] && [ "${inbuxa_deployed:-0}" -eq 0 ]; then
                continue
            fi
            if [ "${writer}" = "euro-office" ] && [ "${euro_office_deployed:-0}" -eq 0 ]; then
                continue
            fi
            pods=""
            if ! pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
                -l "app.kubernetes.io/name=${writer}" -o name 2>/dev/null)"; then
                # A failed read is not "no pod": the lock is left to expire rather
                # than pass to a run while a writer may still be running.
                printf 'WARN: could not ask whether %s stopped; the lock is left to expire\n' "${writer}" >&2
                LEASE_HOLD=yes
                HOLD_REASON="${HOLD_REASON:-writers may still be running}"
                continue
            fi
            if [ -n "${pods}" ]; then
                "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
                    -l "app.kubernetes.io/name=${writer}" \
                    --field-selector=status.phase!=Succeeded,status.phase!=Failed \
                    --timeout=180s >/dev/null 2>&1 || {
                    LEASE_HOLD=yes
                    HOLD_REASON="${HOLD_REASON:-writers may still be running}"
                }
            fi
        done
        # The crontab goes with the pod and the next start writes a fresh one;
        # the web and database fences stay where the failure left them.
        drive_fence_forget_worker
        drive_fence_report best-effort
        # The fences here are left on purpose, but they are still this run's: the
        # next one must not start beside them.
        held="$(drive_fence_held)"
        if [ -n "${held}" ]; then
            LEASE_HOLD=yes
            HOLD_REASON="${held}"
        fi
    fi
    if [ "${LEASE_HOLD}" = no ]; then
        gitops_sync_resume ||
            printf 'WARN: Argo CD auto-sync is still paused; clear the platform-lock sync window on AppProject %s/%s\n' \
                "${ARGOCD_NAMESPACE}" "${ARGOCD_PROJECT}" >&2
        lease_lock_cleanup
    else
        gitops_sync_held_note
        lease_lock_cleanup hold "${HOLD_REASON}"
    fi
}
restore_written=0
LEASE_HOLD=no
HOLD_REASON=""
held=""
# Only what this run changed is put back: a failure while reading must leave a
# workload somebody else scaled down alone.
WRITERS_STOPPED=no
WRITER_REPLICAS=""
SEEDER_SUSPENDED=no
SEEDER_WAS_SUSPENDED=no
# Helper pods carry a name no other run can own, so a lease loss can still clean
# up after this one.
HELPER_SUFFIX="$(date +%s)-$$"
trap 'cleanup_restore_helpers; object_source_cleanup' EXIT

ready_replicas="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud \
    --ignore-not-found -o jsonpath='{.status.readyReplicas}')" ||
    fail "could not read the drive's state; refusing to restore blind"
# Before anything is stopped: a backup this platform cannot take, or a database
# somebody else closed, refuses the run — and a refusal must change nothing.
drive_deployed=0
if ! drive_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud 2>&1 >/dev/null)"; then
    case "$drive_err" in
        *"not found"* | *NotFound*) ;; # a backup that predates the drive
        *) fail "could not ask whether the drive is deployed: ${drive_err}" ;;
    esac
else
    drive_deployed=1
fi
if [ ! -e "$SOURCE/nextcloud-data.tar" ] && [ "$drive_deployed" -eq 1 ]; then
    fail "nextcloud-data.tar is missing but the drive is deployed: the backup is incomplete"
fi
if [ -e "$SOURCE/nextcloud-data.tar" ] && [ ! -s "$SOURCE/nextcloud-data.tar" ]; then
    fail "nextcloud-data.tar is empty: the backup is damaged, not old"
fi
# A backup taken before the audit trail existed has no archive and its manifest
# does not mention it. One whose manifest says it was taken must carry it, or
# the audit trail would be silently lost.
if grep -Fq 'sites-audit' "$SOURCE/MANIFEST" 2>/dev/null; then
    if [ ! -s "$SOURCE/sites-audit.tar" ]; then
        fail "sites-audit.tar is missing or empty but the manifest says it was taken: the backup is incomplete"
    fi
elif [ -e "$SOURCE/sites-audit.tar" ] && [ ! -s "$SOURCE/sites-audit.tar" ]; then
    fail "sites-audit.tar is empty: the backup is damaged, not old"
fi
garage_deployed=0
if ! garage_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get statefulset/garage 2>&1 >/dev/null)"; then
    case "$garage_err" in
        *"not found"* | *NotFound*) ;;
        *) fail "could not ask whether Garage is deployed: ${garage_err}" ;;
    esac
else
    garage_deployed=1
fi
if [ ! -e "$SOURCE/garage-data.tar" ] && [ "$garage_deployed" -eq 1 ]; then
    fail "garage-data.tar is missing but Garage is deployed: the backup is incomplete"
fi
if [ -e "$SOURCE/garage-data.tar" ] && [ ! -s "$SOURCE/garage-data.tar" ]; then
    fail "garage-data.tar is empty: the backup is damaged, not old"
fi
if [ ! -e "$SOURCE/garage-secrets.json" ] && [ "$garage_deployed" -eq 1 ]; then
    fail "garage-secrets.json is missing but Garage is deployed: the backup is incomplete"
fi
if [ -e "$SOURCE/garage-secrets.json" ]; then
    if [ ! -s "$SOURCE/garage-secrets.json" ]; then
        fail "garage-secrets.json is empty: the backup is damaged, not old"
    fi
    # Every item must be a Garage-owned Secret in this namespace: the file is
    # applied with the operator's credentials, so nothing else may ride along.
    jq -e --arg ns "$TALOS_CLOUD_NAMESPACE" '
        .kind == "List" and (.items | type == "array") and (.items | length > 0)
        and ([ .items[]
            | select(
                (.apiVersion == "v1")
                and (.kind == "Secret")
                and ((.metadata.name // "") | startswith("garage-"))
                and (.metadata.namespace == $ns)
              ) ] | length) == (.items | length)
        and ([ .items[].metadata.name ] | unique | length) == (.items | length)
    ' "$SOURCE/garage-secrets.json" >/dev/null 2>&1 ||
        fail "garage-secrets.json is not a valid list of Garage Secrets for ${TALOS_CLOUD_NAMESPACE}"
fi
gateway_deployed=0
if ! gateway_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment/s3-gateway 2>&1 >/dev/null)"; then
    case "$gateway_err" in
        *"not found"* | *NotFound*) ;;
        *) fail "could not ask whether the S3 gateway is deployed: ${gateway_err}" ;;
    esac
else
    gateway_deployed=1
fi
if [ ! -e "$SOURCE/s3-gateway-state.tar" ] && [ "$gateway_deployed" -eq 1 ]; then
    fail "s3-gateway-state.tar is missing but the S3 gateway is deployed: the backup is incomplete"
fi
if [ -e "$SOURCE/s3-gateway-state.tar" ] && [ ! -s "$SOURCE/s3-gateway-state.tar" ]; then
    fail "s3-gateway-state.tar is empty: the backup is damaged, not old"
fi
if [ ! -e "$SOURCE/s3-gateway-secrets.json" ] && [ "$gateway_deployed" -eq 1 ]; then
    fail "s3-gateway-secrets.json is missing but the S3 gateway is deployed: the backup is incomplete"
fi
if [ -e "$SOURCE/s3-gateway-secrets.json" ]; then
    if [ ! -s "$SOURCE/s3-gateway-secrets.json" ]; then
        fail "s3-gateway-secrets.json is empty: the backup is damaged, not old"
    fi
    jq -e --arg ns "$TALOS_CLOUD_NAMESPACE" '
        .kind == "List" and (.items | type == "array") and (.items | length > 0)
        and ([ .items[]
            | select(
                (.apiVersion == "v1")
                and (.kind == "Secret")
                and (((.metadata.name // "") | startswith("s3-gateway"))
                  or ((.metadata.name // "") | startswith("s3-member-")))
                and (.metadata.namespace == $ns)
              ) ] | length) == (.items | length)
        and ([ .items[].metadata.name ] | unique | length) == (.items | length)
    ' "$SOURCE/s3-gateway-secrets.json" >/dev/null 2>&1 ||
        fail "s3-gateway-secrets.json is not a valid list of S3 gateway Secrets for ${TALOS_CLOUD_NAMESPACE}"
fi
# Argo CD self-heals a stopped writer back to its manifest scale; the deny
# sync window holds auto-sync until the platform is ready to serve again.
gitops_sync_pause ||
    fail "could not pause Argo CD's auto-sync; refusing to restore under it"
drive_fence_check_database
suspend_seeder
WRITERS_STOPPED=yes
stopped_workloads=(deployment/keycloak deployment/forgejo deployment/sites \
    deployment/sites-sync deployment/sites-sessions)
# The storage service administers the S3 gateway's state in every environment,
# and the importer writes member objects through it, so both stop with the store
# they talk to.
for storage_client in deployment/sites-storage deployment/sites-importer; do
    if ! storage_client_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get "${storage_client}" 2>&1 >/dev/null)"; then
        case "${storage_client_err}" in
        *"not found"* | *NotFound*) ;;
        *) fail "could not ask whether ${storage_client} is deployed: ${storage_client_err}" ;;
        esac
    else
        stopped_workloads+=("${storage_client}")
    fi
done
# EuroOffice owns a database of its own, which the dump drops and recreates: a
# session left open blocks the DROP DATABASE, so it stops with the writers.
euro_office_deployed=0
for database_client in deployment/euro-office; do
    if ! database_client_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get "${database_client}" 2>&1 >/dev/null)"; then
        case "${database_client_err}" in
        *"not found"* | *NotFound*) ;;
        *) fail "could not ask whether ${database_client} is deployed: ${database_client_err}" ;;
        esac
    else
        euro_office_deployed=1
        stopped_workloads+=("${database_client}")
    fi
done
# Inbuxa writes its message blobs straight to the environment's Object Storage:
# it stops with the gateway so the bucket is replaced with nothing reading it.
inbuxa_deployed=0
if ! inbuxa_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment/inbuxa 2>&1 >/dev/null)"; then
    case "${inbuxa_err}" in
    *"not found"* | *NotFound*) ;;
    *) fail "could not ask whether deployment/inbuxa is deployed: ${inbuxa_err}" ;;
    esac
else
    inbuxa_deployed=1
    stopped_workloads+=(deployment/inbuxa)
fi
if [ "$garage_deployed" -eq 1 ]; then
    # Garage's clients stop before it and come back after it, so nothing talks
    # to a store whose metadata and credentials are being replaced.
    for workload in deployment/garage-webui; do
        if ! garage_client_err="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get "$workload" 2>&1 >/dev/null)"; then
            case "${garage_client_err}" in
            *"not found"* | *NotFound*) ;;
            *) fail "could not ask whether ${workload} is deployed: ${garage_client_err}" ;;
            esac
        else
            stopped_workloads+=("$workload")
        fi
    done
    stopped_workloads+=(statefulset/garage)
fi
if [ "$gateway_deployed" -eq 1 ]; then
    stopped_workloads+=(deployment/s3-gateway)
fi
for workload in "${stopped_workloads[@]}"; do
    # Its own scale is recorded first: a workload somebody had scaled down is put
    # back down, not started by this run's cleanup.
    if ! replicas="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get "$workload" \
        -o jsonpath='{.spec.replicas}' 2>/dev/null)"; then
        fail "could not read ${workload}'s scale; refusing to stop it blind"
    fi
    [ -n "${replicas}" ] || replicas=1
    if [ "${workload}" = "deployment/s3-gateway" ] && [ "${replicas}" = "0" ]; then
        # A backup interrupted after it stopped the gateway leaves it at 0 with
        # the pre-stop scale recorded on the Deployment.
        if ! recorded_gateway="$(s3_gateway_stop_record_get)"; then
            fail "could not read the S3 gateway stop record; refusing to guess its scale"
        fi
        if [[ "${recorded_gateway}" =~ ^[1-9][0-9]*$ ]]; then
            replicas="${recorded_gateway}"
        fi
    fi
    if [ "${workload}" = "deployment/inbuxa" ] && [ "${replicas}" = "0" ]; then
        # A backup this run interrupted leaves Inbuxa at 0 with its pre-stop
        # scale recorded on the Deployment: that is the scale to bring back.
        if ! recorded_inbuxa="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get "${workload}" \
            -o jsonpath='{.metadata.annotations.talos-cloud\.local/inbuxa-stopped-scale}' 2>/dev/null)"; then
            fail "could not read the inbuxa stop record; refusing to guess its scale"
        fi
        case "${recorded_inbuxa}" in
            '') ;;
            *[!0-9]* | 0) fail "the inbuxa stop record '${recorded_inbuxa}' is not a positive scale; refusing to guess" ;;
            *) replicas="${recorded_inbuxa}" ;;
        esac
    fi
    WRITER_REPLICAS="${WRITER_REPLICAS} ${workload}=${replicas}"
    if [ "${workload}" = "deployment/inbuxa" ] && [ "${replicas}" != "0" ]; then
        # Record the scale before stopping it: a run killed mid-restore leaves
        # the record for the next run (backup or restore) to start it again.
        inbuxa_record="$(jq -nc --arg k "talos-cloud.local/inbuxa-stopped-scale" --arg v "${replicas}" \
            '{metadata:{annotations:{($k):$v}}}')"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment/inbuxa \
            --type merge -p "${inbuxa_record}" >/dev/null ||
            fail "could not record the inbuxa scale; refusing to stop it blind"
    fi
    if [ "${workload}" = "statefulset/garage" ]; then
        if [ "${replicas}" = 0 ]; then
            if ! recorded_garage="$(garage_stop_record_get)"; then
                fail "could not read the Garage stop record; refusing to guess its scale"
            fi
            if [[ "${recorded_garage}" =~ ^[1-9][0-9]*$ ]]; then
                GARAGE_FOUND_REPLICAS="${recorded_garage}"
            else
                GARAGE_FOUND_REPLICAS=0
            fi
        else
            GARAGE_FOUND_REPLICAS="${replicas}"
            # A backup may be the next thing to run if this restore dies before
            # its restart; leave the pre-stop scale where it will look for it.
            garage_stop_record_set "${replicas}" ||
                fail "could not record the Garage stop on its StatefulSet"
        fi
    fi
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale "$workload" --replicas=0 >/dev/null 2>&1 || true
done
# The drive is the one writer that stays up: the fence is the whole of its
# safety — maintenance mode for the web side and the crontab for its worker.
# The database tier is taken later, before the dump: Nextcloud's `occ` needs
# the database, and the extraction re-applies the web fence through it.
# `--allow-stop` is the lost-cluster path: a drive that cannot answer is
# stopped instead of refusing a recovery it is the reason for.
drive_fence_up --allow-stop
# Every writer that was stopped is waited for: a Keycloak or sites pod still
# committing while the dump is applied puts its rows back afterwards.
for writer in forgejo keycloak sites sites-sync sites-sessions sites-storage sites-importer garage-webui garage s3-gateway inbuxa euro-office; do
    if [ "${writer}" = "garage" ] && [ "$garage_deployed" -eq 0 ]; then continue; fi
    if [ "${writer}" = "s3-gateway" ] && [ "$gateway_deployed" -eq 0 ]; then continue; fi
    if [ "${writer}" = "inbuxa" ] && [ "${inbuxa_deployed:-0}" -eq 0 ]; then continue; fi
    if [ "${writer}" = "euro-office" ] && [ "${euro_office_deployed:-0}" -eq 0 ]; then continue; fi
    # Completed Job pods share the app label,
    # and are never deleted; wait on live pods.
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
        -l "app.kubernetes.io/name=${writer}" \
        --field-selector=status.phase!=Succeeded,status.phase!=Failed \
        --timeout=120s >/dev/null ||
        fail "${writer} did not stop; refusing to restore under a writer"
done

printf '==> Forgejo data\n'
# From here on a failure leaves the platform stopped rather than half-restored.
# (nothing has been written yet)
# The override replaces the container, so it must carry the same pinned
# reference: an override that names `busybox` undoes the digest above.
forgejo_busybox="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/forgejo/k8s/forgejo.yaml | head -1)"
[ -n "$forgejo_busybox" ] || fail "the forgejo manifests name no pinned busybox to run the restore with"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" run "forgejo-restore-${HELPER_SUFFIX}" --restart=Never \
    --image="$forgejo_busybox" \
    --overrides="{\"spec\":{\"containers\":[{\"name\":\"forgejo-restore\",\"image\":\"$forgejo_busybox\",\"command\":[\"sh\",\"-c\",\"sleep 3600\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/data\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"forgejo-data-pvc\"}}]}}" \
    >/dev/null || fail "could not start the restore pod"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=condition=Ready "pod/forgejo-restore-${HELPER_SUFFIX}" --timeout=120s >/dev/null ||
    fail "the restore pod never became ready"
restore_written=1
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "forgejo-restore-${HELPER_SUFFIX}" -- \
    sh -ec 'find /data -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +; tar xzf - -C /data' <"$SOURCE/forgejo-data.tar" ||
    fail "extracting the forge data failed"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod "forgejo-restore-${HELPER_SUFFIX}" --ignore-not-found >/dev/null

# Only when the backup carries it: one taken before the audit trail existed has
# no archive. The rest of the sites volume is rebuilt, so only the audit trail
# is restored, through a helper mounting the same claim.
if [ -s "$SOURCE/sites-audit.tar" ]; then
    printf '==> Portal audit trail\n'
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" run "sites-audit-restore-${HELPER_SUFFIX}" --restart=Never \
        --image="$forgejo_busybox" \
        --overrides="{\"spec\":{\"containers\":[{\"name\":\"sites-audit-restore\",\"image\":\"$forgejo_busybox\",\"command\":[\"sh\",\"-c\",\"sleep 3600\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/data\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"sites-data-pvc\"}}]}}" \
        >/dev/null || fail "could not start the audit restore pod"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=condition=Ready "pod/sites-audit-restore-${HELPER_SUFFIX}" --timeout=120s >/dev/null ||
        fail "the audit restore pod never became ready"
    restore_written=1
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" cp "$SOURCE/sites-audit.tar" \
        "sites-audit-restore-${HELPER_SUFFIX}:/tmp/sites-audit.tar" >/dev/null ||
        fail "could not copy the audit archive into the pod"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "sites-audit-restore-${HELPER_SUFFIX}" -- \
        sh -ec 'umask 077
            tar tzf /tmp/sites-audit.tar > /tmp/sites-audit.list || exit 1
            if grep -Ev "^audit(/|$)" /tmp/sites-audit.list | grep -q .; then echo "the audit archive has an entry outside audit/" >&2; exit 1; fi
            if grep -Eq "(^|/)\.\.(/|$)" /tmp/sites-audit.list; then echo "the audit archive has a parent traversal" >&2; exit 1; fi
            work="$(mktemp -d)"
            if [ -s /tmp/sites-audit.list ]; then
                tar xzf /tmp/sites-audit.tar -C "$work" || exit 1
                if [ -n "$(find "$work" ! -type d ! -type f)" ]; then echo "the audit archive has a non-regular entry" >&2; exit 1; fi
                if [ ! -d "$work/audit" ]; then echo "the audit archive top-level audit entry is not a directory" >&2; exit 1; fi
                rm -rf /data/audit
                mv "$work/audit" /data/audit
            else
                rm -rf /data/audit
            fi
            rm -rf "$work"; rm -f /tmp/sites-audit.tar /tmp/sites-audit.list
            if [ -d /data/audit ]; then chmod 700 /data/audit; find /data/audit -type f -exec chmod 600 {} +; fi' ||
        fail "extracting the audit trail failed"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod "sites-audit-restore-${HELPER_SUFFIX}" --ignore-not-found >/dev/null
fi

# Only when the backup carries it: one taken before the drive existed has no
# archive, and restoring an absent one is not an error.
if [ -s "$SOURCE/nextcloud-data.tar" ]; then
    printf '==> Nextcloud data\n'
    # The archive is copied into the pod first, then read twice: `config` cannot
    # be emptied or replaced wholesale, because the chart mounts files inside it
    # and the kernel answers EBUSY to removing one and EROFS to overwriting one.
    # Two ways in. A drive that runs is extracted through its own pod, which is
    # the layout it reads. A drive that cannot start — the case this script
    # exists for, where the database it needs is the one being restored — has no
    # such pod, so a helper mounts the claim instead; it takes the volume by
    # force and hands it back owned by www-data.
    if [ "${ready_replicas:-0}" -eq 0 ]; then
        printf '    the drive does not run: extracting through the volume\n'
        nextcloud_busybox="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/nextcloud/k8s/helmchart.yaml | head -1)"
        [ -n "$nextcloud_busybox" ] || fail "the nextcloud manifests name no pinned busybox"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale deployment/nextcloud --replicas=0 >/dev/null ||
            fail "could not stop the drive for the extraction"
        # ReadWriteOnce: the claim is not free until the old pod has let go, and a
        # helper that asks too early never becomes ready.
        if [ -n "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
            -l app.kubernetes.io/name=nextcloud -o name 2>/dev/null)" ]; then
            "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
                -l app.kubernetes.io/name=nextcloud \
                --field-selector=status.phase!=Succeeded,status.phase!=Failed \
                --timeout=180s >/dev/null ||
                fail "the drive's pod did not stop before the extraction"
        fi
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" run "nextcloud-restore-${HELPER_SUFFIX}" --restart=Never \
            --image="$nextcloud_busybox" \
            --overrides="{\"spec\":{\"containers\":[{\"name\":\"nextcloud-restore\",\"image\":\"$nextcloud_busybox\",\"command\":[\"sh\",\"-c\",\"sleep 1800\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/www\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"nextcloud-data-pvc\"}}]}}" \
            >/dev/null || fail "could not start the extraction pod"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=condition=Ready "pod/nextcloud-restore-${HELPER_SUFFIX}" --timeout=180s >/dev/null ||
            fail "the extraction pod never became ready"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" cp "$SOURCE/nextcloud-data.tar" \
            "nextcloud-restore-${HELPER_SUFFIX}:/tmp/nextcloud-data.tar" >/dev/null ||
            fail "could not copy the archive into the extraction pod"
        restore_written=1
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "nextcloud-restore-${HELPER_SUFFIX}" -- \
            sh -ec 'cd /www && find data custom_apps themes -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + && tar xzf /tmp/nextcloud-data.tar -C /www --exclude="config/*" && tar xzf /tmp/nextcloud-data.tar -C /www config/config.php && chown -R 33:33 /www && rm -f /tmp/nextcloud-data.tar' ||
            fail "extracting the drive failed"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod "nextcloud-restore-${HELPER_SUFFIX}" --ignore-not-found >/dev/null
    else
        drive_pod="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
            -l app.kubernetes.io/name=nextcloud -o jsonpath='{.items[0].metadata.name}')"
        [ -n "$drive_pod" ] || fail "the drive reports a ready replica but has no pod"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" cp "$SOURCE/nextcloud-data.tar" \
            "${drive_pod}:/tmp/nextcloud-data.tar" -c nextcloud >/dev/null ||
            fail "could not copy the archive into the drive's pod"
        # `kubectl cp` keeps the source mode, and a 0600 archive is unreadable to
        # the user that extracts it.
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "$drive_pod" -c nextcloud -- \
            chmod 644 /tmp/nextcloud-data.tar >/dev/null 2>&1 || true
        restore_written=1
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "$drive_pod" -c nextcloud -- \
            runuser -u www-data -- sh -ec 'cd /var/www/html && find data custom_apps themes -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + && tar xzf /tmp/nextcloud-data.tar -C /var/www/html --exclude="config/*" && tar xzf /tmp/nextcloud-data.tar -C /var/www/html config/config.php' ||
            fail "extracting the drive failed"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "$drive_pod" -c nextcloud -- \
            rm -f /tmp/nextcloud-data.tar >/dev/null 2>&1 || true
    fi
fi

printf '==> Garage data\n'
# The drive's files live in Garage: its two volumes go back through a helper that
# mounts the same claims. The store is stopped with the other writers, so the
# claims are free and nothing can write while they are replaced.
if [ "$garage_deployed" -eq 1 ] && [ -s "$SOURCE/garage-data.tar" ]; then
    garage_restore_helper="garage-restore-${HELPER_SUFFIX}"
    garage_volume_pod_start "${garage_restore_helper}"
    restore_written=1
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "${garage_restore_helper}" -- \
        sh -ec 'find /var/lib/garage/meta /var/lib/garage/data -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + && tar xzf - -C /var/lib/garage && chown -R 1000:1000 /var/lib/garage' \
        <"$SOURCE/garage-data.tar" ||
        fail "extracting Garage's volumes failed"
    garage_volume_pod_delete "${garage_restore_helper}" ||
        fail "the Garage restore helper pod did not go"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" apply -f "$SOURCE/garage-secrets.json" >/dev/null ||
        fail "restoring Garage's secrets failed"
fi

printf '==> S3 gateway state\n'
# The gateway owns the member credentials, bucket records and usage counters;
# its state claim goes back with the gateway stopped and the secrets reapplied.
if [ "$gateway_deployed" -eq 1 ] && [ -s "$SOURCE/s3-gateway-state.tar" ]; then
    gateway_restore_helper="s3-gateway-restore-${HELPER_SUFFIX}"
    s3_gateway_volume_pod_start "${gateway_restore_helper}"
    restore_written=1
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "${gateway_restore_helper}" -- \
        sh -ec 'cd /state && find . -mindepth 1 -maxdepth 1 -exec rm -r -- {} + 2>/dev/null; tar xzf - -C /state && chown -R 1000:1000 /state' \
        <"$SOURCE/s3-gateway-state.tar" ||
        fail "extracting the S3 gateway state failed"
    s3_gateway_volume_pod_delete "${gateway_restore_helper}" ||
        fail "the S3 gateway restore helper pod did not go"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" apply -f "$SOURCE/s3-gateway-secrets.json" >/dev/null ||
        fail "restoring the S3 gateway's secrets failed"
fi

printf '==> Object data\n'
# The member buckets and the Inbuxa blobs live in the environment's Object
# Storage, not on a volume: each snapshot keeps them under objects/<bucket>/ and
# goes straight back to the bucket it came from with the environment's S3 key.
restore_written=1
object_restore_copy "${SOURCE_ARG}" "$SOURCE/objects-inventory.json" || fail "restoring the object data failed"

# The extraction replaced the drive's config.php, and with it the maintenance
# fence: taken again before the database is reopened, or the pod serves beside a
# database about to be replaced.
# Re-read readiness after the fence: the pod it found is the pod the extraction
# can use, and one that went away must not be copied through.
if [ "${drive_deployed:-0}" -eq 1 ]; then
    drive_fence_reapply_web
    ready_replicas="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud \
        --ignore-not-found -o jsonpath='{.status.readyReplicas}' 2>/dev/null)" ||
        fail "could not read the drive's state before its extraction"
fi

# The dump drops and recreates every database, so the fence's database tier
# goes on now, after the extraction and its web re-fence are done: it needs
# every session gone, and the drive must not reconnect while the dump runs.
drive_fence_up --database

printf '==> Postgres\n'
# The dump is what the closed database is for: it drops and recreates every
# database, and a surviving connection blocks the drop.
stage_dump
# The dump drops and recreates databases: from what it touches on, a failure
# leaves the writers stopped, however far the earlier steps got.
restore_written=1
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec statefulset/postgresql -- \
    psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q -f /tmp/restore.dump ||
    fail "restoring the dump failed"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec statefulset/postgresql -- rm -f /tmp/restore.dump >/dev/null 2>&1 || true
# The dump drops and recreates the database, which comes back open; this is for
# the path where it did not need recreating. The drive must not restart on a
# database that refuses connections, so the fence goes back before it does.
drive_fence_down fatal --partial database

printf '==> Restarting\n'
if [ "$garage_deployed" -eq 1 ]; then
    if [ "${GARAGE_FOUND_REPLICAS:-0}" -gt 0 ]; then
        garage_start || fail "Garage did not come back on the restored volumes"
    fi
fi
# The gateway reconciles its usage counters against the backend before it
# serves, so its restart waits for Garage to answer on the local/demo path.
if [ "$gateway_deployed" -eq 1 ]; then
    saved=""
    for entry in ${WRITER_REPLICAS}; do
        if [ "${entry%%=*}" = "deployment/s3-gateway" ]; then saved="${entry##*=}"; fi
    done
    if [ -n "${saved}" ] && [ "${saved}" != 0 ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale deployment/s3-gateway --replicas="${saved}" >/dev/null ||
            fail "could not restart the S3 gateway on the restored state"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/s3-gateway --timeout=300s >/dev/null ||
            fail "the S3 gateway did not come back on the restored state"
        s3_gateway_stop_record_clear ||
            printf 'WARN: the S3 gateway is up but its stop record could not be cleared\n' >&2
    fi
fi
if [ "$garage_deployed" -eq 1 ]; then
    # Garage's console was stopped for the restore: it comes back on the
    # restored metadata and credentials before the rest of the platform serves,
    # at the scale it had before. One that was already at 0 stays down.
    for workload in deployment/garage-webui; do
        saved=""
        for entry in ${WRITER_REPLICAS}; do
            if [ "${entry%%=*}" = "${workload}" ]; then saved="${entry##*=}"; fi
        done
        [ -n "${saved}" ] || continue
        [ "${saved}" != 0 ] || continue
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale "$workload" --replicas="${saved}" >/dev/null ||
            fail "could not restart ${workload} on the restored Garage credentials"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status "$workload" --timeout=300s >/dev/null ||
            fail "${workload} did not come back on the restored Garage credentials"
    done
fi
for workload in deployment/sites-storage deployment/sites-importer deployment/inbuxa; do
    saved=""
    for entry in ${WRITER_REPLICAS}; do
        if [ "${entry%%=*}" = "${workload}" ]; then saved="${entry##*=}"; fi
    done
    [ -n "${saved}" ] || continue
    [ "${saved}" != 0 ] || continue
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale "$workload" --replicas="${saved}" >/dev/null ||
        fail "could not restart ${workload} on the restored storage"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status "$workload" --timeout=300s >/dev/null ||
        fail "${workload} did not come back on the restored storage"
    if [ "${workload}" = "deployment/inbuxa" ]; then
        inbuxa_record="$(jq -nc --arg k "talos-cloud.local/inbuxa-stopped-scale" \
            '{metadata:{annotations:{($k):null}}}')"
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment/inbuxa \
            --type merge -p "${inbuxa_record}" >/dev/null 2>&1 ||
            printf 'WARN: the inbuxa stop record could not be cleared\n' >&2
    fi
done
for workload in deployment/sites-sync deployment/sites-sessions \
    deployment/sites deployment/forgejo deployment/keycloak deployment/euro-office; do
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale "$workload" --replicas=1 >/dev/null 2>&1 || true
done
for workload in statefulset/postgresql deployment/forgejo deployment/keycloak; do
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status "$workload" --timeout=300s >/dev/null ||
        fail "$workload did not come back"
done
# The drive always comes back through a fresh pod: its directories were replaced
# underneath the running one, so its opcache, its init container's chown and the
# hook that re-copies the theme all belong to the state before the restore.
if [ "${drive_deployed:-0}" -eq 1 ]; then
    # The lost-cluster path stops the drive for its extraction, so it is scaled
    # back here — before the wait, or the wait has nothing to wait for.
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale deployment/nextcloud --replicas=1 >/dev/null ||
        fail "could not start the drive on the restored files"
    # The first pod exists only to be replaced, and the database is already open:
    # its worker is fenced before its schedule can fire, not after it is deleted.
    wait_drive_pods_ready "the drive on the restored files"
    drive_fence_forget_worker
    drive_fence_up worker
    old_drive_pod="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
        -l app.kubernetes.io/name=nextcloud -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)" ||
        fail "could not read the drive's pod before restarting it"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod -l app.kubernetes.io/name=nextcloud \
        --ignore-not-found >/dev/null ||
        fail "could not restart the drive on the restored files"
    # The replacement writes its crontab from the image as it starts, and the
    # database fence is already released: its worker is fenced as soon as that
    # pod answers, not after a rollout that can take minutes.
    if [ -n "${old_drive_pod}" ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete "pod/${old_drive_pod}" \
            --timeout=180s >/dev/null ||
            fail "the drive's old pod did not go"
    fi
    # Every container, the cron sidecar included: fenced while that one still
    # starts, the worker reads as absent and its schedule runs unfenced.
    wait_drive_pods_ready "the drive's replacement pod"
    drive_fence_forget_worker
    drive_fence_up worker
    drive_fence_reconcile_web
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/nextcloud --timeout=600s >/dev/null ||
        fail "the drive did not come back on the restored files"
fi

# The seeder writes to the database, so it resumes only now that every writer
# has proven it starts on the restored state. The fence goes last, and only the
# part this run took: a fence the operator put up stays up.
drive_fence_down fatal
# A seeder this run suspended is the one thing it would leave off for good: a
# failure here is the run's, not a warning.
if [ "${SEEDER_SUSPENDED}" = yes ] && [ "${SEEDER_WAS_SUSPENDED}" = no ]; then
    if ! resume_seeder; then
        LEASE_HOLD=yes
        HOLD_REASON="${HOLD_REASON:-seeder suspended}"
        fail "the seeder is still suspended; resume it with 'make seed'"
    fi
fi
gitops_sync_resume ||
    printf 'WARN: Argo CD auto-sync is still paused; clear the platform-lock sync window on AppProject %s/%s\n' \
        "${ARGOCD_NAMESPACE}" "${ARGOCD_PROJECT}" >&2
lease_lock_cleanup
trap - EXIT
object_source_cleanup
printf '\nRestored from %s\n' "${SOURCE_ARG}"
printf 'Run "make creds" to confirm the accounts came back with their databases.\n'
