#!/usr/bin/env bash
# Restores a backup written by `backup.sh`.
#
#   restore.sh --verify <dir>   restore the dump into a scratch database and check
#                               it, touching nothing that is running
#   restore.sh --all <dir>      the real thing: stop the writers, restore the
#                               data, bring the platform back on it
#
# `--verify` exists because a restore that has never been exercised is a hope.
# Running it after every backup is the cheap habit; `--all` is the one you use
# when the cluster is already lost.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

fail() {
    printf 'FATAL: %s\n' "$1" >&2
    exit 1
}

MODE="${1:-}"
SOURCE="${2:-}"
case "$MODE" in
    --verify | --all) ;;
    *) fail "usage: restore.sh <--verify|--all> <backup-dir>" ;;
esac
[ -d "$SOURCE" ] || fail "no such backup directory: $SOURCE"
[ -s "$SOURCE/postgres.dump" ] || fail "the backup has no postgres.dump"
SOURCE="$(cd "$SOURCE" && pwd)"

psql_sql() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
        psql -U postgres -d postgres -v ON_ERROR_STOP=1 "$@"
}

# The dump is copied into the pod and read with `-f`: piping a megabyte into
# `kubectl exec -i` hangs once psql stops reading, and a restore that hangs is
# indistinguishable from one that is working.
stage_file() { # <local-file> <pod-path>
    local src="$1" dst="$2" pod
    pod="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
        -l app.kubernetes.io/name=postgresql -o jsonpath='{.items[0].metadata.name}')"
    [ -n "$pod" ] || fail "no postgres pod to copy into"
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" cp "$src" "${pod}:${dst}" >/dev/null ||
        fail "could not copy ${src} into the pod"
}

stage_dump() {
    # `kubectl cp` takes a pod, not a workload: the StatefulSet's pod is named for
    # its ordinal, which is stable, but it is looked up rather than assumed.
    local pod staged
    pod="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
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
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" cp "$staged" \
        "${pod}:/tmp/restore.dump" >/dev/null || fail "could not copy the dump into the pod"
    rm -f "$staged"
}

if [ "$MODE" = "--verify" ]; then
    # Each database in a `pg_dumpall` is its own `\connect` section, and the
    # sections collide if loaded into one database: two of them define a
    # `federated_user`. Every database therefore gets its own scratch copy, which
    # is what a real restore does too.
    printf '==> Restoring each database into a scratch copy\n'
    SCRATCH_DIR="$(mktemp -d)"
    trap 'rm -rf "$SCRATCH_DIR"' EXIT

    databases="$(grep -E '^\\connect ' "$SOURCE/postgres.dump" | awk '{print $2}' |
        tr -d '"' | sort -u | grep -vx template1 || true)"
    [ -n "$databases" ] || fail "the dump names no database to restore"

    restored=0
    tables_total=0
    while IFS= read -r db; do
        [ -n "$db" ] || continue
        scratch="${db}_restore_check"
        # The per-database section is cut here, on the host: filtering inside
        # `kubectl exec` puts three levels of quoting between the pattern and awk,
        # and the first version of this silently matched nothing.
        awk -v want="$db" '
            /^\\connect / { cur = $2; gsub(/"/, "", cur); next }
            cur != want { next }
            /^(CREATE|DROP|ALTER) (DATABASE|ROLE)/ { next }
            { print }
        ' "$SOURCE/postgres.dump" >"$SCRATCH_DIR/${db}.sql"
        [ -s "$SCRATCH_DIR/${db}.sql" ] || fail "the ${db} section of the dump is empty"

        psql_sql -c "DROP DATABASE IF EXISTS \"${scratch}\"" >/dev/null
        psql_sql -c "CREATE DATABASE \"${scratch}\"" >/dev/null
        stage_file "$SCRATCH_DIR/${db}.sql" /tmp/restore-section.sql
        if ! "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
            psql -U postgres -d "${scratch}" -v ON_ERROR_STOP=1 -q -f /tmp/restore-section.sql \
            >/dev/null 2>&1; then
            psql_sql -c "DROP DATABASE IF EXISTS \"${scratch}\"" >/dev/null || true
            fail "the ${db} section does not restore into a fresh database"
        fi
        tables="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
            psql -U postgres -d "${scratch}" -tAc \
            "select count(*) from information_schema.tables where table_schema = 'public'" |
            tr -d '[:space:]')"
        psql_sql -c "DROP DATABASE IF EXISTS \"${scratch}\"" >/dev/null
        printf '    %-12s %s tables\n' "$db" "${tables:-0}"
        restored=$((restored + 1))
        tables_total=$((tables_total + ${tables:-0}))
    done <<<"$databases"

    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
        rm -f /tmp/restore-section.sql >/dev/null 2>&1 || true
    [ "$tables_total" -gt 0 ] || fail "the dump restored no tables at all"
    printf 'Verified: %s database(s), %s tables, each into a scratch copy and dropped.\n' \
        "$restored" "$tables_total"
    exit 0
fi

# ── the real restore ─────────────────────────────────────────────────────────
printf '==> Stopping the writers\n'
# One trap for the whole stopped phase: a helper that survives a failure keeps
# its ReadWriteOnce claim, and a writer that survives it would write into a
# half-restored volume. It is installed here, not inside the drive's block, so a
# backup taken before the drive existed is covered too.
cleanup_restore_helpers() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod forgejo-restore --ignore-not-found >/dev/null 2>&1 || true
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod nextcloud-restore --ignore-not-found >/dev/null 2>&1 || true
    # Before anything has been written, a failure leaves the cluster exactly as
    # it was, so the writers go back up. After it, they stay down on purpose: a
    # drive started on restored files beside the old database (or the reverse)
    # mutates a state nobody meant to create — the operator decides from there.
    if [ "${restore_written:-0}" -eq 0 ]; then
        for workload in deployment/keycloak deployment/forgejo deployment/nextcloud \
            deployment/sites deployment/sites-sync deployment/sites-sessions; do
            "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale "$workload" --replicas=1 >/dev/null 2>&1 || true
        done
        resume_seeder
        # Only a fence this run put up is this run's to take down: a drive that
        # was already quiesced was quiesced for a reason.
        if [ "${we_fenced:-no}" = yes ]; then
            nextcloud_occ maintenance:mode --off >/dev/null 2>&1 || true
        fi
        resume_nextcloud_cron best-effort
    else
        printf 'The restore failed after data was written: the writers stay stopped.\n' >&2
        printf 'Nothing has been served from a half-restored state; fix and re-run restore.sh.\n' >&2
        # The drive's pod may have been recreated on the half-restored files; it
        # writes, so it goes. Its next start also writes the crontab back from
        # the image, which is what makes the retry possible after a failure here.
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale deployment/nextcloud --replicas=0 >/dev/null 2>&1 || true
        resume_nextcloud_cron best-effort
    fi
}
# The drive is quiesced, never stopped: maintenance mode refuses writes while the
# pod keeps its claim, its image and its place in the deployment. It is stopped
# for nothing — its database connections are ended instead, which is all a
# `DROP DATABASE` needs.
nextcloud_occ() { # <args…> — stderr is kept: a silent failure here is a live writer
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud -- \
        runuser -u www-data -- php /var/www/html/occ "$@"
}
# shellcheck source=src/scripts/nextcloud-fence.sh
. src/scripts/nextcloud-fence.sh
nextcloud_maintenance() { # <on|off> — idempotent, applied and read back
    local want="$1" current
    # A drive with no ready pod is not writing anything, and it is exactly the
    # state a previous failed restore leaves: asking it for a maintenance flag
    # would stop the recovery.
    if [ "$want" = on ] && [ "${ready_replicas:-0}" -eq 0 ]; then
        # No ready replica is not the same as no writer: a pod that is starting
        # or restarting still holds the volume and the database. Ask it to fence
        # itself if it can, and do not fail the restore when it cannot.
        if [ -z "$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
            -l app.kubernetes.io/name=nextcloud -o name 2>/dev/null)" ]; then
            echo "    the drive has no pod: nothing to quiesce"
            return 0
        fi
        # A fence that is already up is not this run's to lift: the state is
        # recorded as found before anything is decided about it.
        case "$(nextcloud_occ maintenance:mode 2>/dev/null || true)" in
            *"currently enabled"*)
                was_quiesced=yes
                return 0
                ;;
            *"currently disabled"*) was_quiesced=no ;;
        esac
        if ! nextcloud_occ maintenance:mode --on >/dev/null 2>&1; then
            echo "    the drive's pod cannot be fenced; it is stopped for the extraction"
            "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale deployment/nextcloud --replicas=0 >/dev/null ||
                fail "the drive can neither be fenced nor stopped"
            return 0
        fi
        we_fenced=yes
        return 0
    fi
    current="$(nextcloud_occ maintenance:mode 2>/dev/null || true)"
    # `if`, not `[ … ] && return`: a failing test as the last command of the arm
    # would return non-zero and `set -e` would end the script.
    case "$current" in
        *"currently enabled"*) if [ "$want" = on ]; then return 0; fi ;;
        *"currently disabled"*) if [ "$want" = off ]; then return 0; fi ;;
        *)
            if [ "$want" = off ]; then
                # Nobody can say whether the fence is up, so it is not this
                # run's to lift; leaving it beats clearing somebody's fence.
                echo "    the drive's maintenance state is unreadable; leaving it"
                return 0
            fi
            # Fencing blind would leave the run unable to tell its own fence from
            # an operator's, and the cleanup would clear the wrong one.
            fail "the drive's maintenance state is unreadable; refusing to fence blind"
            ;;
    esac
    nextcloud_occ maintenance:mode "--$want" >/dev/null ||
        fail "could not turn maintenance mode ${want}: the drive would keep writing"
    if [ "$want" = on ]; then we_fenced=yes; fi
    nextcloud_occ maintenance:mode 2>/dev/null |
        grep -qi "currently $([ "$want" = on ] && echo enabled || echo disabled)" ||
        fail "the drive reports the wrong maintenance state after '${want}'"
}
# A CronJob has no replicas to scale: `scale` against it answers "not scalable"
# and the seeder keeps reconciling the realm into the database every minute.
suspend_seeder() {
    if "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get cronjob seeder >/dev/null 2>&1; then
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" patch cronjob/seeder --type merge \
            -p '{"spec":{"suspend":true}}' >/dev/null ||
            fail "could not suspend the seeder; it would keep writing to the database"
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod -l app.kubernetes.io/name=seeder \
            --ignore-not-found >/dev/null ||
            fail "could not stop the running seeder; it would keep writing to the database"
        # Suspending stops the next run; a pod already running still writes, and
        # its delete is asynchronous.
        if [ -n "$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
            -l app.kubernetes.io/name=seeder -o name 2>/dev/null)" ]; then
            "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=delete pod \
                -l app.kubernetes.io/name=seeder --timeout=120s >/dev/null ||
                fail "the running seeder did not stop; it would keep writing to the database"
        fi
    fi
}
resume_seeder() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" patch cronjob/seeder --type merge \
        -p '{"spec":{"suspend":false}}' >/dev/null 2>&1 || true
}
restore_written=0
we_fenced=no
trap cleanup_restore_helpers EXIT
ready_replicas="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment nextcloud \
    --ignore-not-found -o jsonpath='{.status.readyReplicas}')" ||
    fail "could not read the drive's state; refusing to restore blind"
# Read before anything fences it, so the cleanup can tell whose fence it is.
# Three outcomes, not two: a state nobody could read is not "off", and clearing
# it would undo a fence somebody put up on purpose.
was_quiesced=unknown
if [ "${ready_replicas:-0}" -gt 0 ]; then
    case "$(nextcloud_occ maintenance:mode 2>/dev/null || true)" in
        *"currently enabled"*) was_quiesced=yes ;;
        *"currently disabled"*) was_quiesced=no ;;
    esac
fi
suspend_seeder
for workload in deployment/keycloak deployment/forgejo deployment/sites \
    deployment/sites-sync deployment/sites-sessions; do
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale "$workload" --replicas=0 >/dev/null 2>&1 || true
done
# The drive is the one writer that stays up: maintenance mode fences the web
# side, the crontab fences the worker, and `nextcloud_maintenance` refuses to
# continue unless the web fence is really on.
nextcloud_maintenance on
if ! pods_err="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
    -l app.kubernetes.io/name=nextcloud -o name 2>&1 >/dev/null)" || [ -n "$pods_err" ]; then
    case "$pods_err" in
        "") ;;
        *"not found"* | *NotFound*) ;;
        *) fail "could not ask for the drive's pods: ${pods_err}" ;;
    esac
fi
if [ -n "$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
    -l app.kubernetes.io/name=nextcloud -o name 2>/dev/null)" ]; then
    pause_nextcloud_cron
fi
# Every writer that was stopped is waited for: a Keycloak or sites pod still
# committing while the dump is applied puts its rows back afterwards.
for writer in forgejo keycloak sites sites-sync sites-sessions; do
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=delete pod \
        -l "app.kubernetes.io/name=${writer}" --timeout=120s >/dev/null ||
        fail "${writer} did not stop; refusing to restore under a writer"
done

printf '==> Forgejo data\n'
# From here on a failure leaves the platform stopped rather than half-restored.
# (nothing has been written yet)
# The override replaces the container, so it must carry the same pinned
# reference: an override that names `busybox` undoes the digest above.
forgejo_busybox="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/forgejo/k8s/forgejo.yaml | head -1)"
[ -n "$forgejo_busybox" ] || fail "the forgejo manifests name no pinned busybox to run the restore with"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" run forgejo-restore --restart=Never \
    --image="$forgejo_busybox" \
    --overrides="{\"spec\":{\"containers\":[{\"name\":\"forgejo-restore\",\"image\":\"$forgejo_busybox\",\"command\":[\"sh\",\"-c\",\"sleep 3600\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/data\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"forgejo-data-pvc\"}}]}}" \
    >/dev/null || fail "could not start the restore pod"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=condition=Ready pod/forgejo-restore --timeout=120s >/dev/null ||
    fail "the restore pod never became ready"
restore_written=1
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i forgejo-restore -- \
    sh -ec 'find /data -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +; tar xzf - -C /data' <"$SOURCE/forgejo-data.tar" ||
    fail "extracting the forge data failed"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod forgejo-restore --ignore-not-found >/dev/null

# Only when the backup carries it: one taken before the drive existed has no
# archive, and restoring an absent one is not an error.
# A backup taken before the drive existed has no archive. A platform that *runs*
# the drive and is handed one without it would get the old files beside a
# restored database, so that is a damaged backup, not an old one.
drive_deployed=0
if ! drive_err="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment nextcloud 2>&1 >/dev/null)"; then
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
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale deployment/nextcloud --replicas=0 >/dev/null ||
            fail "could not stop the drive for the extraction"
        # ReadWriteOnce: the claim is not free until the old pod has let go, and a
        # helper that asks too early never becomes ready.
        if [ -n "$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
            -l app.kubernetes.io/name=nextcloud -o name 2>/dev/null)" ]; then
            "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=delete pod \
                -l app.kubernetes.io/name=nextcloud --timeout=180s >/dev/null ||
                fail "the drive's pod did not stop before the extraction"
        fi
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" run nextcloud-restore --restart=Never \
            --image="$nextcloud_busybox" \
            --overrides="{\"spec\":{\"containers\":[{\"name\":\"nextcloud-restore\",\"image\":\"$nextcloud_busybox\",\"command\":[\"sh\",\"-c\",\"sleep 1800\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/www\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"nextcloud-data-pvc\"}}]}}" \
            >/dev/null || fail "could not start the extraction pod"
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=condition=Ready pod/nextcloud-restore --timeout=180s >/dev/null ||
            fail "the extraction pod never became ready"
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" cp "$SOURCE/nextcloud-data.tar" \
            nextcloud-restore:/tmp/nextcloud-data.tar >/dev/null ||
            fail "could not copy the archive into the extraction pod"
        restore_written=1
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i nextcloud-restore -- \
            sh -ec 'cd /www && find data custom_apps themes -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + && tar xzf /tmp/nextcloud-data.tar -C /www --exclude="config/*" && tar xzf /tmp/nextcloud-data.tar -C /www config/config.php && chown -R 33:33 /www && rm -f /tmp/nextcloud-data.tar' ||
            fail "extracting the drive failed"
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod nextcloud-restore --ignore-not-found >/dev/null
    else
        drive_pod="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
            -l app.kubernetes.io/name=nextcloud -o jsonpath='{.items[0].metadata.name}')"
        [ -n "$drive_pod" ] || fail "the drive reports a ready replica but has no pod"
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" cp "$SOURCE/nextcloud-data.tar" \
            "${drive_pod}:/tmp/nextcloud-data.tar" -c nextcloud >/dev/null ||
            fail "could not copy the archive into the drive's pod"
        # `kubectl cp` keeps the source mode, and a 0600 archive is unreadable to
        # the user that extracts it.
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i "$drive_pod" -c nextcloud -- \
            chmod 644 /tmp/nextcloud-data.tar >/dev/null 2>&1 || true
        restore_written=1
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i "$drive_pod" -c nextcloud -- \
            runuser -u www-data -- sh -ec 'cd /var/www/html && find data custom_apps themes -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + && tar xzf /tmp/nextcloud-data.tar -C /var/www/html --exclude="config/*" && tar xzf /tmp/nextcloud-data.tar -C /var/www/html config/config.php' ||
            fail "extracting the drive failed"
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i "$drive_pod" -c nextcloud -- \
            rm -f /tmp/nextcloud-data.tar >/dev/null 2>&1 || true
    fi
fi

printf '==> Postgres\n'
# The dump drops and recreates every database, and a surviving connection blocks
# the drop. The drive keeps its pod — an outage is what this design avoids — and
# maintenance mode does not stop its `cron.sh` sidecar, which reconnects every
# five minutes on its own. So the database is closed to new connections for the
# duration: ending the current ones is not enough when something retries.
pg_sql() { # <sql> — the fence must hold, so an error here stops the restore
    # ON_ERROR_STOP, because `psql -c` exits 0 after an SQL error otherwise: the
    # fence would look applied while it was not.
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
        psql -U postgres -d postgres -v ON_ERROR_STOP=1 -tAc "$1" >/dev/null
}
# A backup taken before the drive existed has no `nextcloud` database to fence,
# and the dump will create it.
drive_db="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
    psql -U postgres -d postgres -tAc \
    "select 1 from pg_database where datname = 'nextcloud'" | tr -d '[:space:]')" ||
    fail "could not ask whether the drive has a database; refusing to restore blind"
if [ "$drive_db" = "1" ]; then
    pg_sql "ALTER DATABASE nextcloud WITH ALLOW_CONNECTIONS false" ||
        fail "could not close the drive's database to new connections"
fi
if [ "$drive_db" = "1" ]; then
    pg_sql "select pg_terminate_backend(pid) from pg_stat_activity where datname = 'nextcloud'" ||
        fail "could not end the drive's database sessions; DROP DATABASE would block"
fi
stage_dump
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
    psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q -f /tmp/restore.dump ||
    fail "restoring the dump failed"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- rm -f /tmp/restore.dump >/dev/null 2>&1 || true
# The dump drops and recreates the database, which comes back open; this is for
# the path where it did not need recreating.
if [ "$drive_db" = "1" ]; then
    pg_sql "ALTER DATABASE nextcloud WITH ALLOW_CONNECTIONS true" ||
        fail "the drive's database is still closed to connections"
fi

printf '==> Restarting\n'
for workload in deployment/sites-sync deployment/sites-sessions \
    deployment/sites deployment/forgejo deployment/keycloak; do
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale "$workload" --replicas=1 >/dev/null 2>&1 || true
done
for workload in statefulset/postgresql deployment/forgejo deployment/keycloak; do
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status "$workload" --timeout=300s >/dev/null ||
        fail "$workload did not come back"
done
# The drive always comes back through a fresh pod: its directories were replaced
# underneath the running one, so its opcache, its init container's chown and the
# hook that re-copies the theme all belong to the state before the restore.
if [ "${drive_deployed:-0}" -eq 1 ]; then
    # The lost-cluster path stops the drive for its extraction, so it is scaled
    # back here — before the wait, or the wait has nothing to wait for.
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale deployment/nextcloud --replicas=1 >/dev/null ||
        fail "could not start the drive on the restored files"
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod -l app.kubernetes.io/name=nextcloud \
        --ignore-not-found >/dev/null ||
        fail "could not restart the drive on the restored files"
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/nextcloud --timeout=600s >/dev/null ||
        fail "the drive did not come back on the restored files"
    # The fresh container writes its crontab from the image, so the fence has to
    # be taken again: until this run's very last step, the new pod must not run
    # background jobs against a database that is still being replaced.
    pause_nextcloud_cron
fi

# Only now: the seeder writes to the database, and it has no business doing that
# until every writer has proven it can start on the restored state. A backup that
# predates the drive has no deployment to talk to.
#
# The fence goes last, and only when nobody read it as already up before this
# run: the restored `config.php` carries whatever the backup was taken under, and
# a fence the operator meant to keep is indistinguishable from one the archive
# happened to hold. A restore exists to give a serving drive back.
resume_nextcloud_cron fatal
if [ "${drive_deployed:-0}" -eq 1 ] && [ "${was_quiesced:-unknown}" != yes ]; then
    nextcloud_maintenance off
fi
resume_seeder
trap - EXIT
printf '\nRestored from %s\n' "$SOURCE"
printf 'Run "make creds" to confirm the accounts came back with their databases.\n'
