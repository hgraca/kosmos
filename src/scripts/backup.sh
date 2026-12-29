#!/usr/bin/env bash
# Dumps the four stores a rebuild cannot recreate: the databases, the forge, the
# drive and Garage's object store.
#
# The cluster is disposable; the data is not. Every other resource is a manifest
# in this repository and comes back with `make apply`, so a backup is exactly
# these four things and nothing else.
#
#   backup.sh [<destination>]
#
# Default destination: storage/backups/<UTC timestamp>/. Writes:
#   postgres.dump      — `pg_dumpall`, so roles and databases come back together
#   forgejo-data.tar   — the forge's working tree, repositories and LFS
#   nextcloud-data.tar — the drive's config, data state, apps and themes
#   sites-audit.tar    — the portal audit trail (/data/audit)
#   garage-data.tar    — Garage's metadata and object data volumes
#   garage-secrets.json — Garage's credentials and per-user S3 key Secrets
#   s3-gateway-state.tar — the S3 gateway's bucket, key and usage state volume
#   s3-gateway-secrets.json — the gateway and per-user S3 key Secrets
#   MANIFEST           — what was taken, from where, and when
#
# With BACKUP_S3_BUCKET set (the in-cluster CronJob in remote environments) the
# snapshot is also uploaded to s3://<bucket>/<prefix>/<stamp>/ — the prefix is
# BACKUP_S3_PREFIX or TALOS_CLOUD_ENV — and snapshots beyond
# BACKUP_RETENTION_COUNT (default 30) are pruned from the bucket. Inside the
# cluster the ServiceAccount replaces the checkout's kubeconfig.
#
# One run at a time: a Lease is taken before the first cluster read, so a second
# backup (or a restore) waits for this one instead of trampling its fence.
set -euo pipefail
umask 077

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
DEST_ARG="${1:-}"

fail() {
    printf 'FATAL: %s\n' "$1" >&2
    exit 1
}

# In-cluster (the backup CronJob) the ServiceAccount's token is the credential
# and there is no kubeconfig file; on a workstation it is the checkout's.
if [ -n "${KUBERNETES_SERVICE_HOST:-}" ]; then
    KUBECTL=(kubectl)
else
    [ -f .kube/config ] || fail "no .kube/config — run this from a checkout, not a worktree without one"
    KUBECTL=(kubectl --kubeconfig ".kube/config")
fi

# shellcheck source=src/scripts/lease-lock.sh
. src/scripts/lease-lock.sh
# shellcheck source=src/scripts/drive-fence.sh
. src/scripts/drive-fence.sh
# shellcheck source=src/scripts/garage-store.sh
. src/scripts/garage-store.sh
# shellcheck source=src/scripts/s3-gateway-store.sh
. src/scripts/s3-gateway-store.sh

HELPER_SUFFIX="$(date +%s)-$$"
GARAGE_HELPER_POD=""
SITES_HELPER_POD=""
SITES_STOPPED=no
SITES_FOUND_REPLICAS=""
SITES_STOP_ANNOTATION="talos-cloud.local/sites-stopped-scale"

sites_stop_record_get() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites \
        -o jsonpath="{.metadata.annotations.${SITES_STOP_ANNOTATION//./\\.}}" 2>/dev/null ||
        return 1
}

sites_stop_record_set() { # <scale>
    local payload
    payload="$(jq -nc --arg k "${SITES_STOP_ANNOTATION}" --arg v "$1" \
        '{metadata:{annotations:{($k):$v}}}')"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment sites \
        --type merge -p "${payload}" >/dev/null 2>&1
}

sites_stop_record_clear() {
    local payload
    payload="$(jq -nc --arg k "${SITES_STOP_ANNOTATION}" \
        '{metadata:{annotations:{($k):null}}}')"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment sites \
        --type merge -p "${payload}" >/dev/null 2>&1
}

sites_stop_writer() {
    local replicas recorded pods
    if ! replicas="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites \
        -o jsonpath='{.spec.replicas}' 2>/dev/null)"; then
        fail "could not read the sites deployment; refusing to snapshot its audit trail blind"
    fi
    [ -n "${replicas}" ] || replicas=1
    if [[ ! "${replicas}" =~ ^[0-9]+$ ]]; then
        fail "the sites deployment's scale '${replicas}' is not a number; refusing to stop it blind"
    fi
    if ! recorded="$(sites_stop_record_get)"; then
        fail "could not read the sites stop record; refusing to stop it blind"
    fi
    if [ "${replicas}" = 0 ]; then
        if [ -n "${recorded}" ]; then
            if [[ ! "${recorded}" =~ ^[1-9][0-9]*$ ]]; then
                fail "the sites stop record '${recorded}' is not a positive scale; refusing to guess"
            fi
            printf 'WARN: sites was left stopped by an interrupted run; restoring scale %s after the snapshot\n' "${recorded}" >&2
            SITES_FOUND_REPLICAS="${recorded}"
            SITES_STOPPED=yes
            if ! pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
                -l app.kubernetes.io/name=sites -o name 2>/dev/null)"; then
                fail "could not ask whether sites stopped; its volume is still in use"
            fi
            if [ -n "${pods}" ]; then
                "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
                    -l app.kubernetes.io/name=sites --timeout=120s >/dev/null ||
                    fail "the sites writer did not finish stopping; its volume is not free to snapshot"
            fi
            return 0
        fi
        # Already stopped by someone else: leave that scale as found.
        SITES_FOUND_REPLICAS=0
        return 0
    fi
    if [ -n "${recorded}" ]; then
        sites_stop_record_clear ||
            printf 'WARN: could not clear a stale sites stop record\n' >&2
    fi
    if ! sites_stop_record_set "${replicas}"; then
        fail "could not record the sites stop scale; refusing to stop it"
    fi
    SITES_FOUND_REPLICAS="${replicas}"
    SITES_STOPPED=yes
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale deployment/sites \
        --replicas=0 >/dev/null ||
        fail "could not stop the sites writer before snapshotting the audit trail"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
        -l app.kubernetes.io/name=sites --timeout=120s >/dev/null ||
        fail "the sites writer did not stop; refusing to snapshot the audit trail under it"
}

sites_start_writer() {
    [ "${SITES_STOPPED}" = yes ] || return 0
    [ -n "${SITES_FOUND_REPLICAS}" ] || SITES_FOUND_REPLICAS=1
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" scale deployment/sites \
        --replicas="${SITES_FOUND_REPLICAS}" >/dev/null || return 1
    if [ "${SITES_FOUND_REPLICAS}" != 0 ]; then
        "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/sites \
            --timeout=300s >/dev/null || return 1
    fi
    sites_stop_record_clear || return 1
    SITES_STOPPED=no
    return 0
}

sites_volume_helper_cleanup() {
    local pods
    if ! pods="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
        -l app.kubernetes.io/name=sites-audit-backup-helper -o name 2>/dev/null)"; then
        fail "could not ask whether a stale sites audit helper pod exists"
    fi
    [ -n "${pods}" ] || return 0
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod \
        -l app.kubernetes.io/name=sites-audit-backup-helper \
        --ignore-not-found >/dev/null ||
        fail "could not remove a stale sites audit helper pod"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
        -l app.kubernetes.io/name=sites-audit-backup-helper --timeout=120s >/dev/null ||
        fail "a stale sites audit helper pod did not go"
}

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
    local held helper_ok=yes sites_helper_gone=yes
    # The helpers hold ReadWriteOnce claims: they go even when the lease was
    # lost, so the next holder is not blocked by this run's pods.
    if [ -n "${GARAGE_HELPER_POD}" ]; then
        if garage_volume_pod_delete "${GARAGE_HELPER_POD}"; then
            GARAGE_HELPER_POD=""
        else
            helper_ok=no
        fi
    fi
    if [ -n "${S3_GATEWAY_HELPER_POD}" ]; then
        if s3_gateway_volume_pod_delete "${S3_GATEWAY_HELPER_POD}"; then
            S3_GATEWAY_HELPER_POD=""
        else
            helper_ok=no
        fi
    fi
    if [ -n "${SITES_HELPER_POD}" ]; then
        if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod "${SITES_HELPER_POD}" \
            --ignore-not-found >/dev/null 2>&1; then
            SITES_HELPER_POD=""
        else
            helper_ok=no
            sites_helper_gone=no
        fi
    fi
    if [ "${LEASE_LOST}" = yes ]; then
        # Another run holds the platform now, and may own the fence: this one
        # reports what it left rather than clearing somebody else's.
        printf 'The backup lease was lost to another run: the fence is left for its holder.\n' >&2
        if [ "${GARAGE_STOPPED}" = yes ]; then
            printf 'WARN: Garage was stopped by this run; the next run restores the scale recorded on its StatefulSet\n' >&2
        fi
        if [ "${S3_GATEWAY_STOPPED}" = yes ]; then
            printf 'WARN: the S3 gateway was stopped by this run; the next run restores the scale recorded on its Deployment\n' >&2
        fi
        if [ "${SITES_STOPPED}" = yes ]; then
            printf 'WARN: the sites writer was stopped by this run; it stays stopped for the next holder\n' >&2
        fi
        if [ "${helper_ok}" = no ]; then
            printf 'WARN: a helper pod could not be removed; the next run cleans it up\n' >&2
        fi
        drive_fence_report best-effort
        held="$(drive_fence_held)"
        if [ -n "${held}" ]; then
            lease_lock_cleanup hold "lease lost: ${held}"
        else
            lease_lock_cleanup
        fi
        return 0
    fi
    if [ "${SITES_STOPPED}" = yes ] && [ "${sites_helper_gone}" = yes ]; then
        if ! sites_start_writer; then
            printf 'WARN: the sites writer did not come back; it stays stopped\n' >&2
        fi
    fi
    if [ "${helper_ok}" = no ]; then
        # A helper still holding its claim keeps its store stopped: it stays
        # stopped and the drive stays fenced until the pod is confirmed gone.
        printf 'WARN: a helper pod could not be removed; Garage and sites stay stopped and fenced\n' >&2
        drive_fence_report best-effort
        lease_lock_cleanup hold "helper pod remains"
        return 0
    fi
    if [ "${GARAGE_STOPPED}" = yes ] && ! garage_start; then
        # The drive cannot serve without its file store: it stays fenced, and the
        # lock is left to expire rather than starting the next run beside it.
        printf 'WARN: Garage did not come back; the drive stays fenced\n' >&2
        drive_fence_report best-effort
        lease_lock_cleanup hold "Garage did not start"
        return 0
    fi
    if [ "${S3_GATEWAY_STOPPED}" = yes ] && ! s3_gateway_start; then
        printf 'WARN: the S3 gateway did not come back\n' >&2
        drive_fence_report best-effort
        lease_lock_cleanup hold "the S3 gateway did not start"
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
    if [ "${SITES_STOPPED}" = yes ]; then
        printf 'The sites writer could not be started: the lock is left to expire.\n' >&2
        lease_lock_cleanup hold "sites did not start"
        return 0
    fi
    lease_lock_cleanup
}
trap cleanup_backup EXIT

# Before the first cluster read: a second run must not read the drive's state
# while this one is between reading it and fencing it.
lease_lock_acquire ||
    fail "another backup or restore holds the backup lock; nothing was copied"

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud >/dev/null 2>&1 ||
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
chmod 700 "$DEST"
DEST="$(cd "$DEST" && pwd)"

printf '==> Quiescing the drive\n'
# The drive writes its own database and its own volume, so the dump and the copy
# have to be taken while it accepts no writes. The fence is one operation: it
# records what it found and the trap above puts back exactly that.
drive_fence_up --require-pod

printf '==> Quiescing Garage\n'
# Member S3 clients are not fenced by Nextcloud's maintenance mode, so the store
# is stopped before any snapshot is taken and stays stopped through the copy.
garage_stop

printf '==> Quiescing the S3 gateway\n'
# The gateway holds the member credentials and bucket records; stopping it
# frees its state claim for the copy.
s3_gateway_stop

printf '==> Postgres\n'
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status statefulset/postgresql --timeout=120s >/dev/null ||
    fail "postgresql is not ready; a dump of a starting server is a dump of nothing"

# `pg_dumpall` streams to stdout; writing it here keeps the whole database in one
# file, roles included, so a restore does not depend on re-running the bootstrap.
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
    pg_dumpall -U postgres --clean --if-exists >"$DEST/postgres.dump" ||
    fail "pg_dumpall failed"
[ -s "$DEST/postgres.dump" ] || fail "the postgres dump is empty"

printf '==> Forgejo data\n'
# Tarred from inside the pod: the volume is a hostPath in development and a PVC
# anywhere else, and the pod is the one place both are the same path.
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i deploy/forgejo -- \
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
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i deployment/nextcloud -c nextcloud -- \
    runuser -u www-data -- tar czf - -C /var/www/html config data custom_apps themes >"$DEST/nextcloud-data.tar" ||
    fail "tar of the drive failed"
[ -s "$DEST/nextcloud-data.tar" ] || fail "the drive archive is empty"

printf '==> Portal audit trail\n'
# The accountability evidence lives on the sites volume and nowhere else, so it
# travels with the backup. Stop the sites writer first: server.js creates and
# appends /data/audit, and a trail created mid-snapshot must not read as
# absent. A live append can leave a partial last line, so the snapshot keeps
# the complete lines only before the archive is built from it.
sites_stop_writer
sites_volume_helper_cleanup
sites_image="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment sites \
    -o jsonpath='{.spec.template.spec.containers[?(@.name=="sites")].image}' 2>/dev/null)" ||
    fail "could not read the sites image for the audit snapshot helper"
[ -n "${sites_image}" ] ||
    fail "the sites deployment names no sites container to take the audit snapshot with"
SITES_HELPER_POD="sites-audit-backup-${HELPER_SUFFIX}"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" run "${SITES_HELPER_POD}" --restart=Never \
    --image="${sites_image}" \
    --labels="app.kubernetes.io/name=sites-audit-backup-helper" \
    --overrides="{\"spec\":{\"containers\":[{\"name\":\"sites-audit-backup\",\"image\":\"${sites_image}\",\"command\":[\"sh\",\"-c\",\"sleep 3600\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/data\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"sites-data-pvc\"}}]}}" \
    >/dev/null || fail "could not start the sites audit backup helper"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=condition=Ready "pod/${SITES_HELPER_POD}" \
    --timeout=120s >/dev/null ||
    fail "the sites audit backup helper never became ready"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "${SITES_HELPER_POD}" -- \
    sh -ec 'umask 077
        # BusyBox tar refuses an empty archive (it fails on an empty file
        # list), so the no-trail case archives an empty audit directory.
        if [ ! -d /data/audit ]; then
            snap="$(mktemp -d)"
            mkdir -p "$snap/audit"
            chmod 700 "$snap" "$snap/audit"
            tar czf - -C "$snap" audit
            rm -rf "$snap"
            exit 0
        fi
        snap="$(mktemp -d)"
        mkdir -p "$snap/audit"
        chmod 700 "$snap" "$snap/audit"
        if [ -f /data/audit/audit.jsonl ]; then
            node -e "const fs=require(\"node:fs\");const out=fs.openSync(process.argv[1],\"w\",0o600);const fd=fs.openSync(\"/data/audit/audit.jsonl\",\"r\");const buf=Buffer.alloc(65536);let carry=Buffer.alloc(0);let n;while((n=fs.readSync(fd,buf,0,buf.length,null))>0){const chunk=carry.length?Buffer.concat([carry,buf.subarray(0,n)]):buf.subarray(0,n);const last=chunk.lastIndexOf(10);if(last===-1){carry=Buffer.from(chunk);continue;}fs.writeSync(out,chunk.subarray(0,last+1));carry=Buffer.from(chunk.subarray(last+1));}fs.closeSync(out);fs.closeSync(fd);" "$snap/audit/audit.jsonl"
            chmod 600 "$snap/audit/audit.jsonl"
        fi
        tar czf - -C "$snap" audit
        rm -rf "$snap"' \
    >"$DEST/sites-audit.tar" ||
    fail "tar of the portal audit trail failed"
[ -s "$DEST/sites-audit.tar" ] || fail "the portal audit archive is empty"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" delete pod "${SITES_HELPER_POD}" \
    --ignore-not-found >/dev/null ||
    fail "the sites audit backup helper pod did not go"
SITES_HELPER_POD=""
sites_start_writer ||
    fail "the sites writer did not come back after the audit snapshot"

printf '==> Garage data\n'
# The drive's files live in Garage now, and its claims are ReadWriteOnce: both
# volumes are copied through a helper that mounts the same claims, then the
# store comes back before the fence is lifted. Garage's dynamic credentials come
# with them: the access-key records live in its metadata, so a fresh cluster
# cannot recreate the Secrets from scratch.
garage_manifest_line=""
garage_secrets_line=""
if [ "${GARAGE_STOPPED}" = yes ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret -o json |
        jq '{
          apiVersion: "v1",
          kind: "List",
          items: [ .items[]
            | select(.metadata.name | startswith("garage-"))
            | {apiVersion: "v1", kind: "Secret",
               metadata: {name: .metadata.name, namespace: .metadata.namespace,
                          labels: (.metadata.labels // {})},
               type: .type, data: .data} ]
        }' >"$DEST/garage-secrets.json" ||
        fail "could not export Garage's secrets"
    jq -e '.items | length > 0' "$DEST/garage-secrets.json" >/dev/null ||
        fail "the Garage secrets export is empty"
    chmod 600 "$DEST/garage-secrets.json"
    GARAGE_HELPER_POD="garage-backup-${HELPER_SUFFIX}"
    garage_volume_pod_start "${GARAGE_HELPER_POD}"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "${GARAGE_HELPER_POD}" -- \
        tar czf - -C /var/lib/garage meta data >"$DEST/garage-data.tar" ||
        fail "tar of Garage's volumes failed"
    [ -s "$DEST/garage-data.tar" ] || fail "the Garage archive is empty"
    garage_volume_pod_delete "${GARAGE_HELPER_POD}" ||
        fail "the Garage backup helper pod did not go"
    GARAGE_HELPER_POD=""
    garage_manifest_line="garage: the garage-meta-pvc and garage-data-pvc volumes"
    garage_secrets_line="garage-secrets: garage-* Secrets (credentials, storage token, per-user S3 keys)"
    garage_start || fail "Garage did not become ready after the backup"
fi

printf '==> S3 gateway state\n'
s3_gateway_manifest_line=""
s3_gateway_secrets_line=""
if [ "${S3_GATEWAY_STOPPED}" = yes ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret -o json |
        jq '{
          apiVersion: "v1",
          kind: "List",
          items: [ .items[]
            | select((.metadata.name | startswith("s3-gateway")) or (.metadata.name | startswith("s3-member-")))
            | {apiVersion: "v1", kind: "Secret",
               metadata: {name: .metadata.name, namespace: .metadata.namespace,
                          labels: (.metadata.labels // {})},
               type: .type, data: .data} ]
        }' >"$DEST/s3-gateway-secrets.json" ||
        fail "could not export the S3 gateway's secrets"
    jq -e '.items | length > 0' "$DEST/s3-gateway-secrets.json" >/dev/null ||
        fail "the S3 gateway secrets export is empty"
    chmod 600 "$DEST/s3-gateway-secrets.json"
    S3_GATEWAY_HELPER_POD="s3-gateway-backup-${HELPER_SUFFIX}"
    s3_gateway_volume_pod_start "${S3_GATEWAY_HELPER_POD}"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i "${S3_GATEWAY_HELPER_POD}" -- \
        tar czf - -C /state . >"$DEST/s3-gateway-state.tar" ||
        fail "tar of the S3 gateway state failed"
    [ -s "$DEST/s3-gateway-state.tar" ] || fail "the S3 gateway state archive is empty"
    s3_gateway_volume_pod_delete "${S3_GATEWAY_HELPER_POD}" ||
        fail "the S3 gateway backup helper pod did not go"
    S3_GATEWAY_HELPER_POD=""
    s3_gateway_manifest_line="s3-gateway-state: the s3-gateway-state-pvc volume"
    s3_gateway_secrets_line="s3-gateway-secrets: s3-gateway, s3-gateway-hetzner and s3-member-* Secrets"
    s3_gateway_start || fail "the S3 gateway did not become ready after the backup"
fi

# The fence goes back before the backup is called successful, and it is checked:
# a drive left answering 503, or a worker left fenced, is a failed backup.
drive_fence_down fatal

manifest_files=(postgres.dump forgejo-data.tar nextcloud-data.tar sites-audit.tar)
if [ -s "$DEST/garage-data.tar" ]; then manifest_files+=(garage-data.tar); fi
if [ -s "$DEST/garage-secrets.json" ]; then manifest_files+=(garage-secrets.json); fi
if [ -s "$DEST/s3-gateway-state.tar" ]; then manifest_files+=(s3-gateway-state.tar); fi
if [ -s "$DEST/s3-gateway-secrets.json" ]; then manifest_files+=(s3-gateway-secrets.json); fi
cat >"$DEST/MANIFEST" <<EOF
taken-at: $(date -u '+%Y-%m-%dT%H:%M:%SZ')
namespace: ${TALOS_CLOUD_NAMESPACE}
postgres: pg_dumpall --clean --if-exists, all databases and roles
forgejo: /data from deploy/forgejo
nextcloud: the nextcloud-data-pvc volume
sites-audit: the portal audit trail (/data/audit) from sites-data-pvc
${garage_manifest_line}
${garage_secrets_line}
${s3_gateway_manifest_line}
${s3_gateway_secrets_line}
sizes:
$(cd "$DEST" && du -h "${manifest_files[@]}" | sed 's/^/  /')
EOF

chmod 600 "$DEST"/*

# Retention: keep the last 30 days of backups (BACKUP_RETENTION_DAYS to
# override). Pruning runs under the lock and only inside a backups/ directory,
# removing only timestamp-named runs so a caller-supplied DEST cannot target
# unrelated directories.
backup_retention_days="${BACKUP_RETENTION_DAYS:-30}"
if [ "$(basename "$(dirname "$DEST")")" = "backups" ]; then
    find "$(dirname "$DEST")" -mindepth 1 -maxdepth 1 -type d \
        -name '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z' \
        ! -path "$DEST" \
        -mmin +"$((backup_retention_days * 1440))" -exec rm -r -- {} + 2>/dev/null ||
        echo "WARN: could not prune old backups in $(dirname "$DEST")" >&2
fi

# Off-site copy: the environment's Object Storage backups bucket, when one is
# configured (BACKUP_S3_BUCKET, set by the in-cluster CronJob). The snapshot
# keeps its timestamp directory under the environment's prefix, and the bucket
# keeps the newest BACKUP_RETENTION_COUNT snapshots (default 30): the stamps
# sort chronologically, so a lexicographic sort is the age order. The local
# retention above pruned by age; pruning happens after a successful upload, so
# a failed copy never removes the previous one.
if [ -n "${BACKUP_S3_BUCKET:-}" ]; then
    s3_endpoint="${BACKUP_S3_ENDPOINT:-nbg1.your-objectstorage.com}"
    s3_region="${BACKUP_S3_REGION:-nbg1}"
    s3_prefix="${BACKUP_S3_PREFIX:-${TALOS_CLOUD_ENV:-}}"
    s3_root="s3://${BACKUP_S3_BUCKET}${s3_prefix:+/${s3_prefix}}"
    stamp="$(basename "${DEST}")"
    s3=(aws --endpoint-url "https://${s3_endpoint}" --region "${s3_region}")

    printf '==> Uploading to %s/%s\n' "${s3_root}" "${stamp}"
    "${s3[@]}" s3 cp --recursive --only-show-errors "${DEST}" "${s3_root}/${stamp}" >/dev/null ||
        fail "uploading the backup to ${s3_root}/${stamp} failed"

    keep="${BACKUP_RETENTION_COUNT:-30}"
    listing="$("${s3[@]}" s3api list-objects-v2 --bucket "${BACKUP_S3_BUCKET}" \
        --prefix "${s3_prefix:+${s3_prefix}/}" --delimiter / \
        --query 'CommonPrefixes[].Prefix' --output text 2>/dev/null | tr '\t' '\n')" ||
        fail "could not list the backups in s3://${BACKUP_S3_BUCKET}"
    stamps="$(printf '%s\n' "${listing}" |
        sed -n 's#.*/\([0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z\)/$#\1#p' | sort)"
    total="$(printf '%s\n' "${stamps}" | grep -c . || true)"
    if [ "${total}" -gt "${keep}" ]; then
        while IFS= read -r old; do
            [ -n "${old}" ] || continue
            printf '==> Pruning %s/%s\n' "${s3_root}" "${old}"
            "${s3[@]}" s3 rm --recursive --only-show-errors "${s3_root}/${old}" >/dev/null ||
                fail "could not prune the old backup ${s3_root}/${old}"
        done <<<"$(printf '%s\n' "${stamps}" | head -n "$((total - keep))")"
    fi
fi

# The lock is held until the last file is written and the old runs are pruned:
# a run that took it from here could be reading a directory this one removes.
lease_lock_cleanup
trap - EXIT
printf '\nBackup written to %s\n' "$DEST"
cat "$DEST/MANIFEST"
