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
# The archive is written to the shared export volume: the same 256 MiB
# headroom the seeder keeps free for the account exports (export_archive_room).
EXPORT_HEADROOM="${EXPORT_HEADROOM_BYTES:-268435456}"
# Never below the seeder's own 268435456-byte reservation.
[ "${EXPORT_HEADROOM}" -ge 268435456 ] 2>/dev/null || EXPORT_HEADROOM=268435456
BACKUP_STAGE_DIR="${BACKUP_STAGE_DIR:-/backup}"
REQUEST_LOG="${BACKUP_REQUEST_LOG:-/tmp/request.log}"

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

# A run killed mid-download (the Job's deadline) leaves a .part on the shared
# volume and the request/result that point at the archive it never published.
# One runner at a time (concurrencyPolicy: Forbid), so anything here is from a
# dead run and is reclaimed now instead of a day later.
rm -f "${EXPORT_BACKUPS}/archives"/*.part 2>/dev/null || true
for request_file in "${EXPORT_BACKUPS}/requests"/*.json; do
    [ -e "${request_file}" ] || continue
    request_id="$(jq -r '.requestId // empty' "${request_file}" 2>/dev/null || true)"
    [[ "${request_id}" =~ ^[0-9a-f]{16,64}$ ]] || continue
    slug="$(jq -r '.slug // empty' "${request_file}" 2>/dev/null || true)"
    [[ "${slug}" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || continue
    result_file="${EXPORT_BACKUPS}/results/${request_id}.json"
    status="$(jq -r '.status // empty' "${result_file}" 2>/dev/null || true)"
    archive_file="${EXPORT_BACKUPS}/archives/${slug}-${request_id}.zip"
    # A claim renames the archive to <slug>.zip.<rand>.downloading and then
    # marks the result claimed: while that .downloading is there (or the
    # result is claimed), the record is live. Anything else without its
    # archive never got published.
    if [ ! -e "${archive_file}" ] && [ "${status}" != "claimed" ]; then
        downloading="$(compgen -G "${EXPORT_BACKUPS}/archives/${slug}.zip.*.downloading" || true)"
        [ -n "${downloading}" ] || rm -f "${request_file}" "${result_file}"
    fi
done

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

# The archive lands on the shared export volume (5 GiB, shared with the sites
# server and the seeder), so the listed size must fit with the seeder's
# 256 MiB headroom before anything is staged or written.
download_archive_room() { # <archives_dir> <bytes>
    local dir="$1" bytes="$2" avail
    avail="$(df -Pk "${dir}" 2>/dev/null | awk 'NR == 2 { print $4 }')" || return 1
    [ -n "${avail}" ] || return 1
    [ $((avail * 1024)) -ge $((bytes + EXPORT_HEADROOM)) ]
}

# Downloads run under the same platform lease as backup.sh, so retention
# pruning cannot take an older snapshot apart while it is being read. Only a
# COMPLETE snapshot is staged, and only the files the archive carries count
# toward the bound (objects/* is excluded).
download_snapshot() {
    # One slug per request, so a second download of the same stamp cannot
    # shadow the first one's ready archive in the export queue.
    local slug="backup-$(printf '%s' "${stamp}" | tr 'A-Z' 'a-z')-${request_id}"
    local listing bytes archive request_file result_file now stage staged_zip
    # Delimited (no --recursive): the direct files only, never the objects/ tree.
    listing="$(set -o pipefail
        object_aws s3 ls "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" 2>/dev/null)" || return 1
    if ! printf '%s\n' "${listing}" | awk '$1 != "PRE" { print $4 }' | grep -qx "COMPLETE"; then
        printf 'the snapshot %s has no COMPLETE marker; an interrupted upload is not downloaded\n' "${stamp}" >"${REQUEST_LOG}"
        return 1
    fi
    bytes="$(printf '%s\n' "${listing}" | awk '$1 != "PRE" { total += $3 } END { print total + 0 }')" || return 1
    if [ "${bytes:-0}" -gt "${EXPORT_MAX}" ]; then
        printf 'the snapshot is %s bytes, over the %s download bound\n' "${bytes}" "${EXPORT_MAX}" >"${REQUEST_LOG}"
        return 1
    fi
    if ! mkdir -p "${EXPORT_BACKUPS}/requests" "${EXPORT_BACKUPS}/results" "${EXPORT_BACKUPS}/archives"; then
        return 1
    fi
    if ! download_archive_room "${EXPORT_BACKUPS}/archives" "${bytes}"; then
        printf 'not enough shared space on the export volume for a %s byte archive\n' "${bytes}" >"${REQUEST_LOG}"
        return 1
    fi
    mkdir -p "${BACKUP_STAGE_DIR}" || return 1
    stage="$(mktemp -d "${BACKUP_STAGE_DIR}/download.XXXXXX")" || return 1
    if ! object_source_fetch "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" "${stage}"; then
        rm -r "${stage}"
        return 1
    fi
    # The zip is built beside the stage, not on the shared volume: its size is
    # only known once written (ZIP headers, incompressible data), so the archive
    # is measured and the volume's room checked for that size before the copy.
    staged_zip="${stage}.zip"
    if ! (umask 077 && cd "${stage}" && zip -qr "${staged_zip}" .); then
        rm -r "${stage}"
        rm -f "${staged_zip}"
        return 1
    fi
    rm -r "${stage}"
    bytes="$(stat -c %s "${staged_zip}")" || {
        rm -f "${staged_zip}"
        printf 'the archive size could not be read\n' >"${REQUEST_LOG}"
        return 1
    }
    if [ "${bytes:-0}" -gt "${EXPORT_MAX}" ]; then
        rm -f "${staged_zip}"
        printf 'the archive is %s bytes, over the %s download bound\n' "${bytes}" "${EXPORT_MAX}" >"${REQUEST_LOG}"
        return 1
    fi
    archive="${EXPORT_BACKUPS}/archives/${slug}-${request_id}.zip"
    request_file="${EXPORT_BACKUPS}/requests/${slug}.${request_id}.json"
    result_file="${EXPORT_BACKUPS}/results/${request_id}.json"
    now="$(( $(date +%s) * 1000 ))"
    # The metadata exists before the archive does, so an archive is never on
    # the volume without the request and result that describe it; the copy is
    # the last step, and a failure removes the metadata with it.
    (umask 077 && jq -nc --arg slug "${slug}" --arg subject "${requested_by}" \
        --arg id "${request_id}" --argjson now "${now}" \
        '{slug: $slug, login: "", subject: $subject, requestId: $id, status: "queued", requestedAt: $now}' \
        >"${request_file}") || {
        rm -f "${staged_zip}"
        return 1
    }
    (umask 077 && jq -nc --arg id "${request_id}" --arg slug "${slug}" --arg subject "${requested_by}" \
        --argjson readyAt "${now}" \
        '{requestId: $id, slug: $slug, login: "", subject: $subject, status: "ready", readyAt: $readyAt}' \
        >"${result_file}") || {
        rm -f "${request_file}" "${staged_zip}"
        return 1
    }
    # Locked against the seeder's export builder: two archives that each see
    # enough room would otherwise both write and eat the reserved headroom.
    if ! (
        exec 9>"${EXPORT_DIR}/.archive-space.lock" || exit 1
        flock 9 || {
            printf 'could not take the shared export lock\n' >"${REQUEST_LOG}"
            exit 1
        }
        download_archive_room "${EXPORT_BACKUPS}/archives" "${bytes}" || {
            printf 'not enough shared space on the export volume for a %s byte archive\n' "${bytes}" >"${REQUEST_LOG}"
            exit 1
        }
        # The archive appears only when complete: the copy lands on .part,
        # which no reader looks at, and the rename publishes it atomically.
        (umask 077 && cp "${staged_zip}" "${archive}.part" && mv "${archive}.part" "${archive}") || exit 1
    ); then
        if [ ! -s "${REQUEST_LOG}" ]; then
            printf 'the archive could not be written to the export volume\n' >"${REQUEST_LOG}"
        fi
        rm -f "${staged_zip}" "${archive}.part" "${archive}" "${request_file}" "${result_file}"
        return 1
    fi
    rm -f "${staged_zip}"
}

run_request() {
    case "${action}" in
        backup)
            mkdir -p "${BACKUP_STAGE_DIR}" || return 1
            env -u KUBECONFIG src/scripts/backup.sh "${BACKUP_STAGE_DIR}/$(date -u +'%Y%m%dT%H%M%SZ')" \
                >"${REQUEST_LOG}" 2>&1 || return 1
            ;;
        verify)
            mkdir -p "${BACKUP_STAGE_DIR}" || return 1
            TMPDIR="${BACKUP_STAGE_DIR}" env -u KUBECONFIG src/scripts/restore.sh --verify \
                "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" >"${REQUEST_LOG}" 2>&1 || return 1
            ;;
        restore)
            mkdir -p "${BACKUP_STAGE_DIR}" || return 1
            TMPDIR="${BACKUP_STAGE_DIR}" env -u KUBECONFIG src/scripts/restore.sh --all \
                "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" >"${REQUEST_LOG}" 2>&1 || return 1
            ;;
        delete)
            LEASE_NAME=platform-lock
            LEASE_LABEL=backup-request
            LEASE_SECONDS="${BACKUP_LOCK_SECONDS:-900}"
            LEASE_WAIT_SECONDS="${BACKUP_LOCK_WAIT_SECONDS:-900}"
            lease_lock_init
            lease_lock_acquire || return 1
            if ! object_aws s3 rm --recursive --only-show-errors \
                "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" >"${REQUEST_LOG}" 2>&1; then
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
    error="$(tail -n 5 "${REQUEST_LOG}" 2>/dev/null | tr '\n' ' ' | cut -c1-500 || true)"
    finish failed "${error:-the ${action} failed}"
    exit 1
fi
