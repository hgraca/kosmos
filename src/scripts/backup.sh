#!/usr/bin/env bash
# Dumps the three volumes a rebuild cannot recreate: the databases, the forge and
# the drive.
#
# The cluster is disposable; the data is not. Every other resource is a manifest
# in this repository and comes back with `make apply`, so a backup is exactly
# these two things and nothing else.
#
#   backup.sh [<destination>]
#
# Default destination: storage/backups/<UTC timestamp>/. Writes:
#   postgres.dump      — `pg_dumpall`, so roles and databases come back together
#   forgejo-data.tar   — the forge's working tree, repositories and LFS
#   nextcloud-data.tar — the drive's files, versions, apps, config and themes
#   MANIFEST           — what was taken, from where, and when
#
# One run at a time: a Lease is taken before the first cluster read, so a second
# backup (or a restore) waits for this one instead of trampling its fence.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
DEST_ARG="${1:-}"

fail() {
    printf 'FATAL: %s\n' "$1" >&2
    exit 1
}

[ -f .kube/config ] || fail "no .kube/config — run this from a checkout, not a worktree without one"

# shellcheck source=src/scripts/lease-lock.sh
. src/scripts/lease-lock.sh
# shellcheck source=src/scripts/drive-fence.sh
. src/scripts/drive-fence.sh

printf '==> Taking the backup lock\n'
LEASE_NAME=platform-lock
LEASE_LABEL=backup
LEASE_SECONDS="${BACKUP_LOCK_SECONDS:-900}"
# A CronJob-shaped caller cannot wait for the holder; a person at `make backup`
# can, and the lease a dead run leaves behind expires within its duration.
if [ -n "${KUBERNETES_SERVICE_HOST:-}" ]; then
    LEASE_WAIT_SECONDS="${BACKUP_LOCK_WAIT_SECONDS:-0}"
else
    LEASE_WAIT_SECONDS="${BACKUP_LOCK_WAIT_SECONDS:-900}"
fi
lease_lock_init

# Whatever ends this run, the lease is released and the drive goes back to the
# state it was found in. A drive a failed restore deliberately left fenced stays
# fenced: this only undoes a fence this run took.
cleanup_backup() {
    local held
    if [ "${LEASE_LOST}" = yes ]; then
        # Another run holds the platform now, and may own the fence: this one
        # reports what it left rather than clearing somebody else's.
        printf 'The backup lease was lost to another run: the fence is left for its holder.\n' >&2
        drive_fence_report best-effort
        held="$(drive_fence_held)"
        if [ -n "${held}" ]; then
            lease_lock_cleanup hold "lease lost: ${held}"
        else
            lease_lock_cleanup
        fi
        return 0
    fi
    drive_fence_down best-effort
    held="$(drive_fence_held)"
    if [ -n "${held}" ]; then
        # A fence that could not be cleared is not a lock to hand on: the next
        # run would start beside it. The lease is left to expire instead.
        printf 'A fence could not be cleared (%s): the lock is left to expire.\n' "${held}" >&2
        lease_lock_cleanup hold "${held}"
        return 0
    fi
    lease_lock_cleanup
}
trap cleanup_backup EXIT

# Before the first cluster read: a second run must not read the drive's state
# while this one is between reading it and fencing it.
lease_lock_acquire ||
    fail "another backup or restore holds the backup lock; nothing was copied"

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" get deployment nextcloud >/dev/null 2>&1 ||
    fail "the drive is not deployed; there is no drive archive to take"

# Named under the lock: a default stamp taken before it would give two runs that
# started in the same second the same directory, and the second would overwrite
# the first.
DEST="${DEST_ARG:-storage/backups/$(date -u '+%Y%m%dT%H%M%SZ')}"
# A destination that already holds a backup is refused: the stamp is a second,
# and two runs serialised within it would otherwise overwrite each other.
if [ -n "$(ls -A "${DEST}" 2>/dev/null)" ]; then
    fail "the destination already holds files: ${DEST}"
fi
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"

printf '==> Quiescing the drive\n'
# The drive writes its own database and its own volume, so the dump and the copy
# have to be taken while it accepts no writes. The fence is one operation: it
# records what it found and the trap above puts back exactly that.
drive_fence_up --require-pod

printf '==> Postgres\n'
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status statefulset/postgresql --timeout=120s >/dev/null ||
    fail "postgresql is not ready; a dump of a starting server is a dump of nothing"

# `pg_dumpall` streams to stdout; writing it here keeps the whole database in one
# file, roles included, so a restore does not depend on re-running the bootstrap.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i statefulset/postgresql -- \
    pg_dumpall -U postgres --clean --if-exists >"$DEST/postgres.dump" ||
    fail "pg_dumpall failed"
[ -s "$DEST/postgres.dump" ] || fail "the postgres dump is empty"

printf '==> Forgejo data\n'
# Tarred from inside the pod: the volume is a hostPath in development and a PVC
# anywhere else, and the pod is the one place both are the same path.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deploy/forgejo -- \
    tar czf - -C /data . >"$DEST/forgejo-data.tar" ||
    fail "tar of /data failed"
[ -s "$DEST/forgejo-data.tar" ] || fail "the forgejo archive is empty"

printf '==> Nextcloud data\n'
# Taken from inside the running pod, which is the volume as the instance sees
# it: the four directories that are the drive — files, config, apps and themes.
# The code is left out, because the image brings it back. The archive keeps the
# `/var/www/html` layout, so a restore extracts the same paths.
# Tarred as www-data, the user that owns the volume: an archive written as root
# restores root-owned files, and the instance cannot write its own drive.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud -- \
    runuser -u www-data -- tar czf - -C /var/www/html config data custom_apps themes >"$DEST/nextcloud-data.tar" ||
    fail "tar of the drive failed"
[ -s "$DEST/nextcloud-data.tar" ] || fail "the drive archive is empty"

# The fence goes back before the backup is called successful, and it is checked:
# a drive left answering 503, or a worker left fenced, is a failed backup.
drive_fence_down fatal

cat >"$DEST/MANIFEST" <<EOF
taken-at: $(date -u '+%Y-%m-%dT%H:%M:%SZ')
namespace: ${KOSMOS_NAMESPACE}
postgres: pg_dumpall --clean --if-exists, all databases and roles
forgejo: /data from deploy/forgejo
nextcloud: the nextcloud-data-pvc volume
sizes:
$(cd "$DEST" && du -h postgres.dump forgejo-data.tar nextcloud-data.tar | sed 's/^/  /')
EOF

# The lock is held until the last file is written: a run that took it from here
# would be reading a directory this one is still filling.
lease_lock_cleanup
trap - EXIT
printf '\nBackup written to %s\n' "$DEST"
cat "$DEST/MANIFEST"
