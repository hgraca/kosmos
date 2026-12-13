#!/usr/bin/env bash
# Restores a backup written by `backup.sh`.
#
#   restore.sh --verify <dir>   restore the dump into a scratch database and check
#                               it, touching nothing that is running
#   restore.sh --all <dir>      the real thing: stop the writers, restore, restart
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
    local pod
    pod="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get pod \
        -l app.kubernetes.io/name=postgresql -o jsonpath='{.items[0].metadata.name}')"
    [ -n "$pod" ] || fail "no postgres pod to copy the dump into"
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" cp "$SOURCE/postgres.dump" \
        "${pod}:/tmp/restore.dump" >/dev/null || fail "could not copy the dump into the pod"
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
        for workload in deployment/keycloak deployment/forgejo deployment/nextcloud deployment/sites \
            deployment/sites-sync deployment/sites-sessions; do
            "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale "$workload" --replicas=1 >/dev/null 2>&1 || true
        done
        resume_seeder
    else
        printf 'The restore failed after data was written: the writers stay stopped.\n' >&2
        printf 'Nothing has been served from a half-restored state; fix and re-run restore.sh.\n' >&2
    fi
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
    fi
}
resume_seeder() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" patch cronjob/seeder --type merge \
        -p '{"spec":{"suspend":false}}' >/dev/null 2>&1 || true
}
restore_written=0
trap cleanup_restore_helpers EXIT
suspend_seeder
for workload in deployment/keycloak deployment/forgejo deployment/nextcloud deployment/sites \
    deployment/sites-sync deployment/sites-sessions; do
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale "$workload" --replicas=0 >/dev/null 2>&1 || true
done
# Every writer, not just the two with volumes: a Keycloak or sites pod that is
# still committing while the dump is applied puts its rows back afterwards.
for writer in forgejo keycloak nextcloud sites sites-sync sites-sessions; do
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
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment nextcloud >/dev/null 2>&1 && drive_deployed=1
if [ ! -e "$SOURCE/nextcloud-data.tar" ] && [ "$drive_deployed" -eq 1 ]; then
    fail "nextcloud-data.tar is missing but the drive is deployed: the backup is incomplete"
fi
if [ -e "$SOURCE/nextcloud-data.tar" ] && [ ! -s "$SOURCE/nextcloud-data.tar" ]; then
    fail "nextcloud-data.tar is empty: the backup is damaged, not old"
fi
if [ -s "$SOURCE/nextcloud-data.tar" ]; then
    printf '==> Nextcloud data\n'
    busybox_image="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/nextcloud/k8s/helmchart.yaml | head -1)"
    [ -n "$busybox_image" ] || fail "the nextcloud manifests name no pinned busybox to run the restore with"
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" run nextcloud-restore --restart=Never \
        --image="$busybox_image" \
        --overrides="{\"spec\":{\"containers\":[{\"name\":\"nextcloud-restore\",\"image\":\"$busybox_image\",\"command\":[\"sh\",\"-c\",\"sleep 3600\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/www\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"nextcloud-data-pvc\"}}]}}" \
        >/dev/null || fail "could not start the restore pod"
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=condition=Ready pod/nextcloud-restore --timeout=120s >/dev/null ||
        fail "the restore pod never became ready"
restore_written=1
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i nextcloud-restore -- \
        sh -ec 'find /www/config /www/data /www/custom_apps /www/themes -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +; tar xzf - -C /www' <"$SOURCE/nextcloud-data.tar" ||
        fail "extracting the drive failed"
    # The pod goes now; the drive stays stopped. It is started with the other
    # writers below — after the database it reads has been restored, not before.
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod nextcloud-restore --ignore-not-found >/dev/null
fi

printf '==> Postgres\n'
stage_dump
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- \
    psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q -f /tmp/restore.dump ||
    fail "restoring the dump failed"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec statefulset/postgresql -- rm -f /tmp/restore.dump >/dev/null 2>&1 || true

printf '==> Restarting\n'
for workload in deployment/sites-sync deployment/sites-sessions \
    deployment/sites deployment/forgejo deployment/nextcloud deployment/keycloak; do
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale "$workload" --replicas=1 >/dev/null 2>&1 || true
done
for workload in statefulset/postgresql deployment/forgejo deployment/nextcloud deployment/keycloak; do
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status "$workload" --timeout=300s >/dev/null ||
        fail "$workload did not come back"
done

# Only now: the seeder writes to the database, and it has no business doing that
# until every writer has proven it can start on the restored state.
resume_seeder
trap - EXIT
printf '\nRestored from %s\n' "$SOURCE"
printf 'Run "make creds" to confirm the accounts came back with their databases.\n'
