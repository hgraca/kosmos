#!/usr/bin/env bash
# Drains backup_requests: the backoffice queues backup / verify / restore /
# download / delete rows in the core database; this runner claims the oldest
# queued one, runs it, and records the outcome. Runs in-cluster as the backup
# ServiceAccount, every minute. The table itself is the portal's DDL.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
CORE_DB="${CORE_DB_NAME:-${BACKUP_REQUESTS_DB:-talos-cloud-core}}"
EXPORT_DIR="${EXPORT_DIR:-/data/export}"
EXPORT_BACKUPS="${EXPORT_DIR}/backups"
EXPORT_MAX="${EXPORT_MAX_BYTES:-1073741824}"

fail() {
    printf 'FATAL: %s\n' "$1" >&2
    exit 1
}

[ -n "${KUBERNETES_SERVICE_HOST:-}" ] || fail "the backup runner runs in-cluster, as the backup ServiceAccount"
KUBECTL=(env -u KUBECONFIG kubectl)
# shellcheck source=src/scripts/object-backup.sh
. src/scripts/object-backup.sh
# shellcheck source=src/scripts/lease-lock.sh
. src/scripts/lease-lock.sh

psql_core() { # SQL on stdin
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i statefulset/postgresql -- \
        psql -U postgres -d "$CORE_DB" -v ON_ERROR_STOP=1 -tAq
}

# No table yet means the portal has never queued anything: nothing to drain.
# A failed query is not an empty answer: fail instead of reporting no work.
table="$(psql_core <<'SQL'
SELECT to_regclass('public.backup_requests');
SQL
)" || fail "the core database could not be read"
[ -n "${table}" ] || exit 0

# The seeder's export sweep only scans the top-level queue directories, so the
# backup download area ages out here: a day, like the account export's TTL.
find "${EXPORT_BACKUPS}/archives" "${EXPORT_BACKUPS}/results" "${EXPORT_BACKUPS}/requests" \
    -type f -mmin +1440 -delete 2>/dev/null || true

# A run killed by the Job deadline leaves its row running: fail what outlived
# the deadline, and keep 30 days of history.
psql_core >/dev/null <<'SQL'
UPDATE backup_requests
SET state = 'failed', error = 'the request timed out', updated_at = now()
WHERE state = 'running' AND updated_at < now() - interval '1 hour';
DELETE FROM backup_requests WHERE created_at < now() - interval '30 days';
SQL

row="$(psql_core <<'SQL'
UPDATE backup_requests SET state = 'running', updated_at = now()
WHERE id = (
  SELECT id FROM backup_requests WHERE state = 'queued'
  ORDER BY created_at LIMIT 1 FOR UPDATE SKIP LOCKED
)
RETURNING id || '|' || action || '|' || stamp || '|' || requested_by;
SQL
)" || fail "the core database could not be updated"
[ -n "${row}" ] || exit 0
IFS='|' read -r request_id action stamp requested_by <<<"${row}"

finish() { # <state> [error]
    local state="$1" error="${2:-}" escaped
    escaped="$(printf '%s' "${error}" | sed "s/'/''/g")"
    psql_core >/dev/null <<SQL
UPDATE backup_requests
SET state = '${state}', error = '${escaped}', updated_at = now()
WHERE id = '${request_id}';
SQL
}

# Downloads run under the same platform lease as backup.sh, so retention
# pruning cannot take an older snapshot apart while it is being read. Only a
# COMPLETE snapshot is staged, and only the files the archive carries count
# toward the bound (objects/* is excluded).
download_snapshot() {
    # One slug per request, so a second download of the same stamp cannot
    # shadow the first one's ready archive in the export queue.
    local slug="backup-$(printf '%s' "${stamp}" | tr 'A-Z' 'a-z')-${request_id}"
    local listing bytes archive now stage
    # Delimited (no --recursive): the direct files only, never the objects/ tree.
    listing="$(set -o pipefail
        object_aws s3 ls "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" 2>/dev/null)" || return 1
    if ! printf '%s\n' "${listing}" | awk '$1 != "PRE" { print $4 }' | grep -qx "COMPLETE"; then
        printf 'the snapshot %s has no COMPLETE marker; an interrupted upload is not downloaded\n' "${stamp}" >/tmp/request.log
        return 1
    fi
    bytes="$(printf '%s\n' "${listing}" | awk '$1 != "PRE" { total += $3 } END { print total + 0 }')" || return 1
    if [ "${bytes:-0}" -gt "${EXPORT_MAX}" ]; then
        printf 'the snapshot is %s bytes, over the %s download bound\n' "${bytes}" "${EXPORT_MAX}" >/tmp/request.log
        return 1
    fi
    mkdir -p /backup || return 1
    stage="$(mktemp -d /backup/download.XXXXXX)" || return 1
    if ! object_source_fetch "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" "${stage}"; then
        rm -r "${stage}"
        return 1
    fi
    if ! mkdir -p "${EXPORT_BACKUPS}/requests" "${EXPORT_BACKUPS}/results" "${EXPORT_BACKUPS}/archives"; then
        rm -r "${stage}"
        return 1
    fi
    archive="${EXPORT_BACKUPS}/archives/${slug}-${request_id}.zip"
    if ! (umask 077 && cd "${stage}" && zip -qr "${archive}" .); then
        rm -r "${stage}"
        return 1
    fi
    rm -r "${stage}"
    bytes="$(stat -c %s "${archive}")" || {
        rm -f "${archive}"
        printf 'the archive size could not be read\n' >/tmp/request.log
        return 1
    }
    if [ "${bytes:-0}" -gt "${EXPORT_MAX}" ]; then
        rm -f "${archive}"
        printf 'the archive is %s bytes, over the %s download bound\n' "${bytes}" "${EXPORT_MAX}" >/tmp/request.log
        return 1
    fi
    now="$(( $(date +%s) * 1000 ))"
    (umask 077 && jq -nc --arg slug "${slug}" --arg subject "${requested_by}" \
        --arg id "${request_id}" --argjson now "${now}" \
        '{slug: $slug, login: "", subject: $subject, requestId: $id, status: "queued", requestedAt: $now}' \
        >"${EXPORT_BACKUPS}/requests/${slug}.${request_id}.json") || return 1
    (umask 077 && jq -nc --arg id "${request_id}" --arg slug "${slug}" --arg subject "${requested_by}" \
        --argjson readyAt "${now}" \
        '{requestId: $id, slug: $slug, login: "", subject: $subject, status: "ready", readyAt: $readyAt}' \
        >"${EXPORT_BACKUPS}/results/${request_id}.json") || return 1
}

run_request() {
    case "${action}" in
        backup)
            mkdir -p /backup || return 1
            env -u KUBECONFIG src/scripts/backup.sh "/backup/$(date -u +'%Y%m%dT%H%M%SZ')" >/tmp/request.log 2>&1 || return 1
            ;;
        verify)
            mkdir -p /backup || return 1
            TMPDIR=/backup env -u KUBECONFIG src/scripts/restore.sh --verify \
                "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" >/tmp/request.log 2>&1 || return 1
            ;;
        restore)
            mkdir -p /backup || return 1
            TMPDIR=/backup env -u KUBECONFIG src/scripts/restore.sh --all \
                "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" >/tmp/request.log 2>&1 || return 1
            ;;
        delete)
            LEASE_NAME=platform-lock
            LEASE_LABEL=backup-request
            LEASE_SECONDS="${BACKUP_LOCK_SECONDS:-900}"
            LEASE_WAIT_SECONDS="${BACKUP_LOCK_WAIT_SECONDS:-900}"
            lease_lock_init
            lease_lock_acquire || return 1
            if ! object_aws s3 rm --recursive --only-show-errors \
                "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" >/tmp/request.log 2>&1; then
                lease_lock_cleanup
                return 1
            fi
            lease_lock_cleanup
            ;;
        download)
            LEASE_NAME=platform-lock
            LEASE_LABEL=backup-request
            LEASE_SECONDS="${BACKUP_LOCK_SECONDS:-900}"
            LEASE_WAIT_SECONDS="${BACKUP_LOCK_WAIT_SECONDS:-900}"
            lease_lock_init
            lease_lock_acquire || return 1
            local rc=0
            download_snapshot || rc=$?
            lease_lock_cleanup
            return "${rc}"
            ;;
        *) fail "unknown backup action: ${action}" ;;
    esac
}

# Not called as an `if` condition: a function called in a test position loses
# `set -e`, so a failed step inside it would read as success.
rc=0
run_request || rc=$?
if [ "${rc}" -eq 0 ]; then
    finish done
else
    error="$(tail -n 5 /tmp/request.log 2>/dev/null | tr '\n' ' ' | cut -c1-500 || true)"
    finish failed "${error:-the ${action} failed}"
    exit 1
fi
