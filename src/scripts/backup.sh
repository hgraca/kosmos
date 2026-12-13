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
#   MANIFEST           — what was taken, from where, and when
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
DEST="${1:-storage/backups/$(date -u '+%Y%m%dT%H%M%SZ')}"

fail() {
    printf 'FATAL: %s\n' "$1" >&2
    exit 1
}

[ -f .kube/config ] || fail "no .kube/config — run this from a checkout, not a worktree without one"

mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"

printf '==> Quiescing the drive\n'
# The drive writes its own database and its own volume, so the dump and the copy
# have to be taken while it accepts no writes. Maintenance mode does that without
# stopping the pod: a stopped pod costs an outage, and on a cluster that runs a
# locally-built image it risks having that image evicted before the drive comes
# back. The copy is taken from inside the running pod, which is the same volume.
occ() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud -- \
        runuser -u www-data -- php /var/www/html/occ "$@"
}
# Whatever ends this run, the drive goes back to the state it was found in — and
# a run that fails while it was quiescing must not leave it on 503 for a reason
# nobody recorded. A drive a failed restore deliberately left in maintenance
# stays there: this only undoes the fence this run took.
# The state is read, not assumed: an unreadable answer is a precondition to stop
# on, because the cleanup below would otherwise turn off a fence this run never
# put up — including one a failed restore left on purpose.
drive_state="$(occ maintenance:mode 2>/dev/null)" ||
    fail "could not read the drive's maintenance state"
case "$drive_state" in
    *"currently enabled"*) was_in_maintenance=yes ;;
    *"currently disabled"*) was_in_maintenance=no ;;
    *) fail "the drive's maintenance state is not something this script knows" ;;
esac
# shellcheck source=src/scripts/nextcloud-fence.sh
. src/scripts/nextcloud-fence.sh
leave_maintenance() {
    if [ "$was_in_maintenance" = no ]; then
        occ maintenance:mode --off >/dev/null 2>&1 || true
    fi
    resume_nextcloud_cron best-effort
}
# Asking for the state it is already in is a failure to `occ`, and a drive a
# failed restore left quiesced must not fail the next backup for that reason.
if [ "$was_in_maintenance" = no ]; then
    occ maintenance:mode --on >/dev/null || fail "could not put the drive into maintenance mode"
fi
# Armed before the cron fence is taken: that fence is this run's to undo whatever
# ends it, and it is taken even when the web fence was already up.
trap leave_maintenance EXIT
pause_nextcloud_cron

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
# it: the four directories that are the drive — files, versions, apps, config and
# themes. The code is left out, because the image brings it back. The archive
# keeps the `/var/www/html` layout, so a restore extracts the same paths.
# Tarred as www-data, the user that owns the volume: an archive written as root
# restores root-owned files, and the instance cannot write its own drive.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud -- \
    runuser -u www-data -- tar czf - -C /var/www/html config data custom_apps themes >"$DEST/nextcloud-data.tar" ||
    fail "tar of the drive failed"
[ -s "$DEST/nextcloud-data.tar" ] || fail "the drive archive is empty"

# Maintenance mode goes off only after the copy, and it is checked: a drive left
# answering 503 is a failed backup, not a successful one.
resume_nextcloud_cron fatal
if [ "$was_in_maintenance" = no ]; then
    occ maintenance:mode --off >/dev/null ||
        fail "the copy is taken but the drive did not leave maintenance mode"
fi
trap - EXIT

cat >"$DEST/MANIFEST" <<EOF
taken-at: $(date -u '+%Y-%m-%dT%H:%M:%SZ')
namespace: ${KOSMOS_NAMESPACE}
postgres: pg_dumpall --clean --if-exists, all databases and roles
forgejo: /data from deploy/forgejo
nextcloud: the nextcloud-data-pvc volume
sizes:
$(cd "$DEST" && du -h postgres.dump forgejo-data.tar nextcloud-data.tar | sed 's/^/  /')
EOF

printf '\nBackup written to %s\n' "$DEST"
cat "$DEST/MANIFEST"
