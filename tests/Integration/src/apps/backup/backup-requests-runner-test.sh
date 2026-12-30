#!/usr/bin/env bash
# The backup-requests runner against stubbed kubectl and aws: it claims a row,
# runs the action, records the outcome. The download branch is exercised end to
# end — the archive is built and export.js, the portal's own consumer, reads it
# as ready and claims it — and every failure path marks the row failed with the
# reason instead of reporting success.

set -euo pipefail

fail() {
  echo "BACKUP REQUESTS RUNNER TEST FAILED: $1" >&2
  exit 1
}

RUNNER="src/scripts/backup-requests.sh"
[ -f "$RUNNER" ] || fail "missing $RUNNER"
bash -n "$RUNNER" || fail "$RUNNER does not parse"

SCRATCH="$(mktemp -d)"
cleanup() { rm -r "$SCRATCH"; }
trap cleanup EXIT
STUB="$SCRATCH/bin"
mkdir -p "$STUB"

cat >"$STUB/kubectl" <<'KUBECTL'
#!/usr/bin/env bash
state="${STUB_KUBECTL_STATE}"
case " $* " in
  *" exec -i statefulset/postgresql "*)
    sql="$(cat)"
    case "$sql" in
      *to_regclass*)
        [ "${STUB_DB_FAIL:-0}" = "1" ] && exit 1
        printf '%s' "${STUB_TABLE-backup_requests}"
        ;;
      *"SET state = 'failed', error = 'the request timed out'"*)
        ;;
      *"SET state = 'running'"*)
        printf '%s' "${STUB_CLAIM:-}"
        ;;
      *"SET state = '"*"', error = '"*)
        printf '%s' "$sql" >"${STUB_FINISH_LOG}"
        ;;
    esac
    exit 0
    ;;
  *" get lease "*)
    case "$*" in
      *"annotations"*) exit 0 ;;
      *"holderIdentity"*"resourceVersion"*)
        [ -f "$state/holder" ] || exit 1
        printf '%s|%s' "$(cat "$state/holder")" "$(cat "$state/rv")"
        ;;
      *"resourceVersion"*)
        [ -f "$state/rv" ] || exit 1
        printf '%s|900|%s' "$(date -u +%Y-%m-%dT%H:%M:%S.000000Z)" "$(cat "$state/rv")"
        ;;
      *"renewTime"*)
        date -u +%Y-%m-%dT%H:%M:%S.000000Z
        ;;
      *"leaseDurationSeconds"*)
        printf '900'
        ;;
      *"ignore-not-found"*|*"-o name"*)
        [ -f "$state/holder" ] || exit 0
        printf 'lease/platform-lock'
        ;;
    esac
    exit 0
    ;;
  *" create -f - "*)
    mkdir -p "$state"
    holder="$(sed -n 's/^ *holderIdentity: "\(.*\)"/\1/p')"
    printf '%s' "$holder" >"$state/holder"
    printf '1' >"$state/rv"
    exit 0
    ;;
  *" patch lease "*)
    if [ -f "$state/rv" ]; then
      printf '%s' "$(( $(cat "$state/rv") + 1 ))" >"$state/rv"
    fi
    case "$*" in
      *"resourceVersion"*) cat "$state/rv" ;;
    esac
    exit 0
    ;;
  *" delete lease "*)
    rm -f "$state/holder" "$state/rv"
    exit 0
    ;;
esac
exit 0
KUBECTL

cat >"$STUB/aws" <<'AWS'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${STUB_AWS_LOG:-/dev/null}"
case " $* " in
  *" s3 ls "*)
    [ "${STUB_LS_FAIL:-0}" = "1" ] && exit 1
    printf '%s\n' "${STUB_LISTING:-}"
    ;;
  *" s3 sync "*)
    [ "${STUB_SYNC_FAIL:-0}" = "1" ] && exit 1
    for last in "$@"; do :; done
    mkdir -p "$last"
    if [ -n "${STUB_SYNC_BYTES:-}" ]; then
      head -c "${STUB_SYNC_BYTES}" /dev/urandom >"$last/postgres.dump"
    else
      printf 'dump\n' >"$last/postgres.dump"
    fi
    printf 'taken-at: now\n' >"$last/MANIFEST"
    ;;
  *" s3 rm "*)
    [ "${STUB_RM_FAIL:-0}" = "1" ] && exit 1
    ;;
esac
exit 0
AWS

cat >"$STUB/df" <<'DF'
#!/usr/bin/env bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf 'stub 10000000 0 %s 0%% /data/export\n' "${STUB_AVAIL_KB:-5000000}"
DF
cat >"$STUB/cp" <<'CP'
#!/usr/bin/env bash
if [ "${STUB_CP_FAIL:-0}" = "1" ]; then
  case "$*" in
    *".part"*) exit 1 ;;
  esac
fi
exec /bin/cp "$@"
CP
chmod +x "$STUB/kubectl" "$STUB/aws" "$STUB/df" "$STUB/cp"

export PATH="$STUB:$PATH"
export KUBERNETES_SERVICE_HOST=stub
export TALOS_CLOUD_ENV=test
export BACKUP_S3_BUCKET=talos-cloud-test-backups
export BACKUP_S3_ENDPOINT=s3.example
export BACKUP_S3_REGION=test
export AWS_ACCESS_KEY_ID=AK AWS_SECRET_ACCESS_KEY=SK
unset KUBECONFIG

STAMP=20261230T070456Z
RID=a1b2c3d4e5f6a1b2c3d4e5f6
SLUG="backup-20261230t070456z-${RID}"
LISTING='2026-12-30 08:08:29      555 MANIFEST
2026-12-30 08:08:29   310392 postgres.dump
2026-12-30 08:08:29        0 COMPLETE
                           PRE objects/'

setup_run() { # <name>
  RUN_DIR="$SCRATCH/$1"
  mkdir -p "$RUN_DIR"
  export STUB_KUBECTL_STATE="$RUN_DIR/kubectl"
  export STUB_FINISH_LOG="$RUN_DIR/finish.log"
  export STUB_AWS_LOG="$RUN_DIR/aws.log"
  export EXPORT_DIR="$RUN_DIR/export"
  export BACKUP_STAGE_DIR="$RUN_DIR/stage"
  export BACKUP_REQUEST_LOG="$RUN_DIR/request.log"
  export STUB_CLAIM="${RID}|download|${STAMP}|admin-sub"
  export STUB_LISTING="$LISTING"
  export STUB_AVAIL_KB=5000000
  unset STUB_LS_FAIL STUB_SYNC_FAIL STUB_SYNC_BYTES STUB_TABLE STUB_DB_FAIL STUB_RM_FAIL \
    STUB_CP_FAIL EXPORT_MAX_BYTES
}

run_runner() { # sets RUN_RC
  set +e
  bash "$RUNNER" >"$RUN_DIR/runner.out" 2>&1
  RUN_RC=$?
  set -e
}

assert_failed() { # <name> <needle>
  [ "$RUN_RC" -ne 0 ] || fail "$1: the runner must exit non-zero"
  grep -Fq "state = 'failed'" "$STUB_FINISH_LOG" || fail "$1: the row must be marked failed"
  grep -Fq "$2" "$STUB_FINISH_LOG" || fail "$1: the error must say '$2'"
  [ -z "$(ls -A "$EXPORT_DIR/backups/archives" 2>/dev/null || true)" ] ||
    fail "$1: a failed download must leave no archive"
}

echo "      - checking a download builds the archive and export.js accepts it"
setup_run download
run_runner
[ "$RUN_RC" -eq 0 ] || fail "the download runner exited ${RUN_RC}: $(tail -3 "$RUN_DIR/runner.out")"
grep -Fq "state = 'done'" "$STUB_FINISH_LOG" || fail "a finished download must mark the row done"
[ -s "$EXPORT_DIR/backups/archives/${SLUG}-${RID}.zip" ] || fail "the archive was not written"
unzip -l "$EXPORT_DIR/backups/archives/${SLUG}-${RID}.zip" | grep -Fq 'postgres.dump' ||
  fail "the archive does not carry the snapshot's files"
node - "$EXPORT_DIR/backups" "$SLUG" "$RID" <<'NODE' || fail "export.js does not accept the runner's records"
const fs = require('node:fs');
const exp = require('./src/apps/sites/export.js');
const [dir, slug, id] = process.argv.slice(2);
const state = exp.status(dir, slug, Date.now(), 'admin-sub');
if (state.status !== 'ready' || state.requestId !== id) {
  console.error('status:', JSON.stringify(state));
  process.exit(1);
}
const claimed = exp.claimArchive(dir, slug, 'admin-sub');
if (!claimed || !fs.existsSync(claimed)) {
  console.error('claim failed');
  process.exit(1);
}
const after = exp.status(dir, slug, Date.now(), 'admin-sub');
if (after.status !== 'none') {
  console.error('after claim:', JSON.stringify(after));
  process.exit(1);
}
NODE
[ -z "$(ls -A "$RUN_DIR/stage" 2>/dev/null || true)" ] ||
  fail "the download staging directory must be removed"
[ -f "$EXPORT_DIR/.archive-space.lock" ] ||
  fail "the room check and copy must hold the export dir's archive-space lock"

echo "      - checking every refusal marks the row failed with its reason"
setup_run no-complete
export STUB_LISTING='2026-12-30 08:08:29      555 MANIFEST
2026-12-30 08:08:29   310392 postgres.dump'
run_runner
assert_failed no-complete "no COMPLETE marker"

setup_run too-big
export STUB_LISTING='2026-12-30 08:08:29   310392 postgres.dump
2026-12-30 08:08:29        0 COMPLETE'
export EXPORT_MAX_BYTES=1000
run_runner
assert_failed too-big "over the 1000 download bound"

setup_run archive-too-big
export STUB_LISTING='2026-12-30 08:08:29       10 postgres.dump
2026-12-30 08:08:29        0 COMPLETE'
export EXPORT_MAX_BYTES=64
run_runner
assert_failed archive-too-big "the archive is"

setup_run ls-fail
export STUB_LS_FAIL=1
run_runner
assert_failed ls-fail "the download failed"

setup_run no-room
export STUB_AVAIL_KB=10
run_runner
assert_failed no-room "not enough shared space"

setup_run sync-fail
export STUB_SYNC_FAIL=1
run_runner
assert_failed sync-fail "the download failed"

# Past the preflight (10 listed bytes, room for them in 256 MiB+1 KiB) but the
# built archive needs more than the 1 KiB of spare room left.
setup_run locked-no-room
export STUB_LISTING='2026-12-30 08:08:29       10 postgres.dump
2026-12-30 08:08:29        0 COMPLETE'
export STUB_SYNC_BYTES=4096
export STUB_AVAIL_KB=262145
run_runner
assert_failed locked-no-room "not enough shared space"

# A failed copy removes the staged zip, the part and the metadata with it.
setup_run copy-fail
export STUB_CP_FAIL=1
run_runner
assert_failed copy-fail "could not be written to the export volume"
[ -z "$(ls -A "$EXPORT_DIR/backups/requests" 2>/dev/null || true)" ] ||
  fail "copy-fail: the request metadata must be removed with the archive"
[ -z "$(ls -A "$EXPORT_DIR/backups/results" 2>/dev/null || true)" ] ||
  fail "copy-fail: the result metadata must be removed with the archive"

echo "      - checking a database read failure is not reported as no work"
setup_run db-fail
export STUB_DB_FAIL=1
run_runner
[ "$RUN_RC" -ne 0 ] || fail "a failed database read must fail the runner, not read as no work"

echo "      - checking a killed run's leftovers are reclaimed on the next run"
setup_run leftovers
mkdir -p "$EXPORT_DIR/backups/archives" "$EXPORT_DIR/backups/requests" "$EXPORT_DIR/backups/results"
printf 'partial' >"$EXPORT_DIR/backups/archives/${SLUG}-${RID}.zip.part"
printf '{"slug":"%s","login":"","subject":"admin-sub","requestId":"%s","status":"queued","requestedAt":1}' \
  "$SLUG" "$RID" >"$EXPORT_DIR/backups/requests/${SLUG}.${RID}.json"
printf '{"requestId":"%s","slug":"%s","login":"","subject":"admin-sub","status":"ready","readyAt":1}' \
  "$RID" "$SLUG" >"$EXPORT_DIR/backups/results/${RID}.json"
export STUB_CLAIM=""
run_runner
[ "$RUN_RC" -eq 0 ] || fail "the idle runner exited ${RUN_RC}"
[ -z "$(ls -A "$EXPORT_DIR/backups/archives" 2>/dev/null || true)" ] ||
  fail "a leftover .part must be removed at the start of the next run"
[ -z "$(ls -A "$EXPORT_DIR/backups/requests" 2>/dev/null || true)" ] ||
  fail "metadata pointing at a missing archive must be removed with it"
[ -z "$(ls -A "$EXPORT_DIR/backups/results" 2>/dev/null || true)" ] ||
  fail "the result pointing at a missing archive must be removed too"

echo "      - checking a download being claimed is left alone by the sweep"
setup_run claiming
mkdir -p "$EXPORT_DIR/backups/archives" "$EXPORT_DIR/backups/requests" "$EXPORT_DIR/backups/results"
printf 'zipped' >"$EXPORT_DIR/backups/archives/${SLUG}.zip.deadbeef.downloading"
printf '{"slug":"%s","login":"","subject":"admin-sub","requestId":"%s","status":"queued","requestedAt":1}' \
  "$SLUG" "$RID" >"$EXPORT_DIR/backups/requests/${SLUG}.${RID}.json"
printf '{"requestId":"%s","slug":"%s","login":"","subject":"admin-sub","status":"ready","readyAt":1}' \
  "$RID" "$SLUG" >"$EXPORT_DIR/backups/results/${RID}.json"
export STUB_CLAIM=""
run_runner
[ "$RUN_RC" -eq 0 ] || fail "the idle runner exited ${RUN_RC}"
[ -s "$EXPORT_DIR/backups/requests/${SLUG}.${RID}.json" ] ||
  fail "a record whose archive is being claimed must keep its metadata"
[ -f "$EXPORT_DIR/backups/archives/${SLUG}.zip.deadbeef.downloading" ] ||
  fail "the sweep must not remove a claimed download"

echo "      - checking delete takes the lease and removes the snapshot prefix"
setup_run delete
export STUB_CLAIM="${RID}|delete|${STAMP}|admin-sub"
run_runner
[ "$RUN_RC" -eq 0 ] || fail "the delete runner exited ${RUN_RC}: $(tail -3 "$RUN_DIR/runner.out")"
grep -Fq "state = 'done'" "$STUB_FINISH_LOG" || fail "a finished delete must mark the row done"
grep -Fq "s3 rm --recursive --only-show-errors s3://talos-cloud-test-backups/test/${STAMP}/" "$STUB_AWS_LOG" ||
  fail "the delete must remove the snapshot prefix from the bucket"
[ -f "$STUB_KUBECTL_STATE/holder" ] || fail "the delete must hold the platform lease"

echo "      - checking no queued row is a quiet success"
setup_run idle
export STUB_CLAIM=""
run_runner
[ "$RUN_RC" -eq 0 ] || fail "an empty queue must exit 0"
[ -e "$STUB_FINISH_LOG" ] && fail "an empty queue must not touch a row"

echo "    backup requests runner behaves as the portal expects"
