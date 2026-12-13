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
# have to be taken with it stopped: a request that commits database metadata
# before the dump and writes the file after it restores into a mismatch that no
# later step can repair.
busybox_image="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/nextcloud/k8s/helmchart.yaml | head -1)"
[ -n "$busybox_image" ] || fail "the nextcloud manifests name no pinned busybox to run the copy with"
# The claim is ReadWriteOnce: a helper left behind holds it, so the Deployment
# cannot come back. Whatever ends this run, the pod goes and the drive returns.
restart_nextcloud() {
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod nextcloud-backup --ignore-not-found >/dev/null 2>&1 || true
    "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale deployment/nextcloud --replicas=1 >/dev/null 2>&1 || true
}
trap restart_nextcloud EXIT
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale deployment/nextcloud --replicas=0 >/dev/null ||
    fail "could not stop nextcloud for the backup"
# Not a best-effort wait: a writer that is still terminating keeps committing to
# the database and the volume, and both copies would then be inconsistent.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=delete pod -l app.kubernetes.io/name=nextcloud \
    --timeout=180s >/dev/null || fail "the drive did not stop; refusing to copy a live volume"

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
# The volume is taken, not the mounted view: the Deployment subPaths it, so a
# tar of /var/www/html would restore into the wrong layout. The code is left out —
# the image brings it back — so what is taken is the drive: files, versions,
# apps, config and themes. It is still stopped from the quiesce above.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" run nextcloud-backup --restart=Never \
    --image="$busybox_image" \
    --overrides="{\"spec\":{\"containers\":[{\"name\":\"nextcloud-backup\",\"image\":\"$busybox_image\",\"command\":[\"sh\",\"-c\",\"sleep 600\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/www\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"nextcloud-data-pvc\"}}]}}" \
    >/dev/null || fail "could not start the copy pod"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" wait --for=condition=Ready pod/nextcloud-backup --timeout=120s >/dev/null ||
    fail "the copy pod never became ready"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i nextcloud-backup -- \
    tar czf - -C /www config data custom_apps themes >"$DEST/nextcloud-data.tar" ||
    fail "tar of the drive failed"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" delete pod nextcloud-backup --ignore-not-found >/dev/null
# The trap restarts the drive on any failure above; here the restart is part of
# the result, so a drive that does not come back fails the backup instead of
# leaving the archive looking like success.
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" scale deployment/nextcloud --replicas=1 >/dev/null ||
    fail "could not start nextcloud again"
"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/nextcloud --timeout=300s >/dev/null ||
    fail "nextcloud did not come back after the copy"
trap - EXIT
[ -s "$DEST/nextcloud-data.tar" ] || fail "the drive archive is empty"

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
