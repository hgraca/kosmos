#!/usr/bin/env bash
# The backoffice backups page: the sites server lists and prunes the backups
# bucket and queues backup/verify/restore/download requests in the core
# database; the backup-requests CronJob drains them as the backup
# ServiceAccount. Contract checks for every piece of that chain.

set -euo pipefail

fail() {
  echo "BACKUP REQUESTS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the backoffice backups page and its runner"

RUNNER="src/scripts/backup-requests.sh"
JOB="src/apps/backup/k8s/requests.yaml"
LIB="src/apps/sites/backups.js"
SERVER="src/apps/sites/server.js"
PAGE="src/apps/sites/platform/src/pages/backoffice/backups/index.astro"
PATCH="gitops/remote-template/manifests/talos-cloud/backup/requests-env-patch.yaml"
for f in "$RUNNER" "$JOB" "$LIB" "$SERVER" "$PAGE" "$PATCH"; do
  [ -f "$f" ] || fail "missing $f"
done
[ -x "$RUNNER" ] || fail "$RUNNER must be executable"
bash -n "$RUNNER" || fail "$RUNNER does not parse"
node --check "$LIB" && node --check "$SERVER" || fail "the sites server scripts must parse"

echo "      - checking the runner drains backup_requests as the backup account"
grep -Fq 'backup_requests' "$RUNNER" || fail "the runner must drain backup_requests"
grep -Fq 'FOR UPDATE SKIP LOCKED' "$RUNNER" || fail "one row per run, claimed atomically"
grep -Fq "SET state = 'running'" "$RUNNER" || fail "a claimed row must be marked running"
grep -Fq "SET state = '\${state}'" "$RUNNER" || fail "the outcome must be recorded on the row"
grep -Fq 'CORE_DB_NAME' "$RUNNER" || fail "the runner must default to the portal's database name"
if grep -Fq '%3N' "$RUNNER"; then fail "BusyBox date has no %N"; fi
for action in 'backup.sh' 'restore.sh --verify' 'restore.sh --all' 'object_source_fetch' 'zip -qr' 's3 rm --recursive' 'lease_lock_acquire'; do
  grep -Fq "${action}" "$RUNNER" || fail "the runner must run ${action}"
done
grep -Fq 'archives/${slug}-${request_id}.zip' "$RUNNER" ||
  fail "the download archive must follow the export queue's archive naming"
grep -Fq 'requests/${slug}.${request_id}.json' "$RUNNER" &&
  grep -Fq 'results/${request_id}.json' "$RUNNER" ||
  fail "the download must write the export queue's request and result records"
grep -Fq 'EXPORT_BACKUPS="${EXPORT_DIR}/backups"' "$RUNNER" ||
  fail "backup downloads must live in their own export area, away from the seeder"
grep -Fq 'EXPORT_MAX' "$RUNNER" || fail "the download must be bounded like the account export"
grep -Fq 's3 ls' "$RUNNER" || fail "the size bound must be checked from the listing before staging"
grep -Fq "awk '\$1 != \"PRE\" { total += \$3 }" "$RUNNER" ||
  fail "the size preflight counts only the direct files, not the objects/ tree"
grep -Fq 'set -o pipefail' "$RUNNER" || fail "a failed listing must fail the size preflight, not read as zero"
if grep -Fq 's3 ls "s3://${BACKUP_S3_BUCKET}/${TALOS_CLOUD_ENV}/${stamp}/" --recursive' "$RUNNER"; then
  fail "the size preflight must not walk the objects/ tree"
fi
grep -Fq 'slug="backup-$(printf' "$RUNNER" && grep -Fq -- '-${request_id}"' "$RUNNER" ||
  fail "each download request needs its own export slug"
grep -Fq '&request=${encodeURIComponent(row.id)}' "$SERVER" ||
  fail "the download link must name the request"
grep -Fc 'TMPDIR="${BACKUP_STAGE_DIR}" env -u KUBECONFIG src/scripts/restore.sh' "$RUNNER" | grep -q '^2$' ||
  fail "restore must stage on the sized /backup volume, not the 1 GiB tmp"
if grep -Fq 'stat -c %s "${archive}" 2>/dev/null || echo 0' "$RUNNER"; then
  fail "an unreadable archive size must fail the download, not read as zero"
fi
grep -Fq 'already queued' "$SERVER" || fail "a duplicate request for the same snapshot must be refused"
grep -Fq 'backup_requests_live_one' "$SERVER" || fail "the live-row rule must be enforced by a unique index"
grep -Fq "error.code === '23505'" "$SERVER" || fail "the unique violation must answer 409"
grep -Fq -- '-mmin +1440 -delete' "$RUNNER" ||
  fail "the backup download area must age out like the account export"
grep -Fq 'stat -c %s "${staged_zip}"' "$RUNNER" || fail "the archive itself must be measured after zipping"
grep -Fq 'download_archive_room "${EXPORT_BACKUPS}/archives" "${bytes}"' "$RUNNER" ||
  fail "the room check must use the completed archive's size"
[ "$(grep -Fc 'download_archive_room "${EXPORT_BACKUPS}/archives"' "$RUNNER")" -ge 2 ] ||
  fail "room is checked before staging and again for the completed archive"
grep -Fq 'cp "${staged_zip}" "${archive}.part" && mv "${archive}.part" "${archive}"' "$RUNNER" ||
  fail "the archive must be zipped on the staging volume, copied when it fits, and published by rename"
grep -Fq 'exec 9>"${EXPORT_DIR}/.archive-space.lock"' "$RUNNER" && grep -Fq 'flock 9' "$RUNNER" ||
  fail "the room check and copy must hold the lock shared with the export builder"
if grep -Fq 'flock -w' "$RUNNER"; then
  fail "the runner runs on BusyBox flock, which has no -w"
fi
# The seeder's export_cleanup only globs ${export_dir}/archives and work; the
# backup download area is under ${export_dir}/backups and ages out in the
# runner itself (see the find above), so cleanup cannot touch a backup part.
if grep -Fq 'backups' src/scripts/export-accounts.sh; then
  fail "the seeder's cleanup must not reach into ${EXPORT_DIR}/backups"
fi
grep -Fq 'mktemp -d "${BACKUP_STAGE_DIR}/download.XXXXXX"' "$RUNNER" ||
  fail "the download stages on the sized backup volume"
grep -Fq 'download_archive_room "${EXPORT_BACKUPS}/archives"' "$RUNNER" ||
  fail "the download must check the shared volume has room before staging"
grep -Fq 'EXPORT_HEADROOM' "$RUNNER" || fail "the archive keeps the seeder's 256 MiB headroom"
grep -Fq 'df -Pk' "$RUNNER" || fail "the room check reads the filesystem's free space"
grep -Fq 'rc=0' "$RUNNER" && grep -Fq 'run_request || rc=$?' "$RUNNER" ||
  fail "the runner must not run its worker in a test position (errexit would be lost)"
if grep -Fq 'CREATE TABLE IF NOT EXISTS backup_requests' "$RUNNER"; then
  fail "the portal owns the backup_requests DDL; the runner must not keep a copy"
fi
grep -Fq "to_regclass('public.backup_requests')" "$RUNNER" ||
  fail "the runner must pass quietly when the table does not exist yet"
grep -Fq "state = 'running' AND updated_at < now() - interval '1 hour'" "$RUNNER" ||
  fail "a run killed by the deadline must not leave its row running"
grep -Fq 'DELETE FROM backup_requests' "$RUNNER" || fail "backup_requests needs retention"
grep -Fq 'download_snapshot' "$RUNNER" || fail "the download must run under the platform lease"
[ "$(grep -Fc 'lease_lock_acquire' "$RUNNER")" -ge 2 ] ||
  fail "delete and download must both take the lease"
grep -Fq 'grep -qx "COMPLETE"' "$RUNNER" || fail "an incomplete snapshot must not be downloaded"
lock_line="$(grep -n '^lease_lock_acquire' src/scripts/restore.sh | head -1 | cut -d: -f1)"
fetch_line="$(grep -n 'object_source_fetch "$SOURCE"' src/scripts/restore.sh | head -1 | cut -d: -f1)"
[ -n "$lock_line" ] && [ -n "$fetch_line" ] && [ "$lock_line" -lt "$fetch_line" ] ||
  fail "restore must take the lock before staging an s3:// source"
grep -Fq 'fail "the core database could not be read"' "$RUNNER" ||
  fail "a failed database query must not read as no work"
grep -Fq 'KUBERNETES_SERVICE_HOST' "$RUNNER" || fail "the runner runs in-cluster only"
grep -Fc 'env -u KUBECONFIG src/scripts/' "$RUNNER" | grep -q '^3$' ||
  fail "the runner must drop an ambient KUBECONFIG for backup.sh and restore.sh"
grep -Fq 'forbidden.hidden = false' "$PAGE" || fail "a refusal must show its notice"
grep -Fq 'env -u KUBECONFIG kubectl' "$RUNNER" || fail "the runner must not honour an ambient KUBECONFIG"

echo "      - checking the CronJob runs every minute with the backup account"
grep -Fq 'schedule: "* * * * *"' "$JOB" || fail "the runner runs every minute"
grep -Fq 'serviceAccountName: backup' "$JOB" || fail "the runner runs as the backup ServiceAccount"
grep -Fq 'concurrencyPolicy: Forbid' "$JOB" || fail "one runner at a time"
grep -Fq 'runAsNonRoot: true' "$JOB" && grep -Fq 'seccompProfile:' "$JOB" ||
  fail "the runner pod carries the namespace posture"
grep -Fq 'name: backup-s3' "$JOB" && grep -Fq 'claimName: sites-data-pvc' "$JOB" ||
  fail "the runner needs the backups bucket key and the shared export volume"
grep -Fq 'name: sites-core-db' "$JOB" || fail "the runner must poll the portal's database"
grep -Fq 'value: /data/export' "$JOB" || fail "the runner writes archives into EXPORT_DIR"
KUSTOMIZATION="gitops/remote-template/manifests/talos-cloud/backup/kustomization.yaml"
grep -Fq 'src/apps/backup/k8s/requests.yaml' "$KUSTOMIZATION" ||
  fail "the remote backup overlay must render the runner"
grep -Fq 'requests-env-patch.yaml' "$KUSTOMIZATION" ||
  fail "the remote backup overlay must patch TALOS_CLOUD_ENV into the runner"
for env in staging prod; do
  grep -Fq 'requests-env-patch.yaml' "gitops/$env/manifests/talos-cloud/backup/kustomization.yaml" ||
    fail "$env must carry the runner overlay"
  grep -Fq "value: $env" "gitops/$env/manifests/talos-cloud/backup/requests-env-patch.yaml" ||
    fail "$env's runner patch must set its own environment name"
done

echo "      - checking the portal routes are admin-gated and the page drives them"
for route in '/backoffice/backups/list' '/backoffice/backups/state' '/backoffice/backups/request' '/backoffice/backups/download'; do
  grep -Fq "'$route'" "$SERVER" || fail "the server must serve $route"
done
grep -Fc "isAdmin(session)" "$SERVER" >/dev/null || fail "the backup routes must check isAdmin"
block="$(awk '/the platform administrator.s backups/,/the person.s own address/' "$SERVER")"
[ "$(grep -c 'isAdmin(session)' <<<"$block")" -ge 4 ] ||
  fail "every backup route must be admin-gated"
grep -Fq 'trustedWriteOrigin' <<<"$block" || fail "the request route must check its origin"
grep -Fq 'administrators only' <<<"$block" || fail "a non-admin must be refused"
grep -Fq 'CREATE TABLE IF NOT EXISTS backup_requests' "$SERVER" ||
  fail "the server must create the backup_requests table"
grep -Fq 'STAMP' "$LIB" && grep -Fq '\d{8}T\d{6}Z' "$LIB" ||
  fail "snapshot stamps must be validated in the portal"
grep -Fq 'sort()' "$LIB" || fail "the S3 listing query must be signed in canonical order"
grep -Fq "delimiter: '/'" "$LIB" || fail "snapshots must be listed delimited, never walking every object"
grep -Fq "join(EXPORT_DIR, 'backups')" "$SERVER" ||
  fail "backup downloads must use their own export area"
if grep -Fq 'backups.deleteSnapshot' "$SERVER"; then
  fail "delete must go through the runner under the platform lock, not the portal"
fi
grep -Fq 'aria-label' "$PAGE" || fail "row buttons need distinct accessible names"
grep -Fq '<caption' "$PAGE" || fail "the snapshots table needs a caption"
grep -Fq 'watchSession' "$PAGE" || fail "the page must follow the backoffice session lifecycle"
grep -Fq 'showForbidden' "$PAGE" || fail "a refused load must clear the view and say so"
grep -Fq 'MANIFEST' "$PAGE" || fail "the page should show the snapshot MANIFEST it fetches"
[ -f src/apps/sites/test/backups.test.js ] || fail "the backups bucket client needs its stub-fetch test"
grep -Fq 'name: backup-s3' src/apps/sites/k8s/sites.yaml || fail "sites must read the backups bucket from backup-s3"
grep -Fq 'key: bucket' src/apps/sites/k8s/sites.yaml || fail "sites must read the bucket name from the secret"
grep -Fq 'optional: true' src/apps/sites/k8s/sites.yaml || fail "local has no backup-s3 Secret"
for needle in '/backoffice/backups/list' '/backoffice/backups/state' '/backoffice/backups/request'; do
  grep -Fq "$needle" "$PAGE" || fail "the page must call $needle"
done
grep -Fq 'data-backup-now' "$PAGE" || fail "the page must offer Back up now"
for label in 'Verify' 'Download' 'Restore' 'Delete'; do
  grep -Fq "'$label'" "$PAGE" || fail "the page must offer the $label action"
done
grep -Fq 'Type the snapshot stamp to confirm' "$PAGE" ||
  fail "restore and delete must be typed-stamp confirmed"
for path in src/apps/sites/platform/src/pages/backoffice/index.astro \
  src/apps/sites/platform/src/pages/backoffice/compliance/index.astro \
  src/apps/sites/platform/src/pages/backoffice/usage/index.astro; do
  grep -Fq "label: 'Backups', href: '/backoffice/backups'" "$path" ||
    fail "every backoffice page must carry the Backups nav item"
done
grep -Fq "href: '/backoffice/backups'" "$PAGE" || fail "the backups page must carry the nav item"

echo "    backoffice backups page and runner are valid"
