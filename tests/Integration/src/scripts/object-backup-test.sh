#!/usr/bin/env bash
# Member objects and Inbuxa blobs live in the environment's Object Storage, not
# on a cluster volume, so the backup copies them inside Object Storage into the
# snapshot (server-side, metadata intact) and a restore copies them back from
# it. This checks the wiring in the two scripts and exercises the copy in both
# directions against a stub `aws`.

set -euo pipefail

fail() {
  echo "OBJECT BACKUP TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the object-data backup and restore"

LIB="src/scripts/object-backup.sh"
BACKUP="src/scripts/backup.sh"
RESTORE="src/scripts/restore.sh"
for f in "$LIB" "$BACKUP" "$RESTORE"; do
  [ -f "$f" ] || fail "missing $f"
  bash -n "$f" || fail "$f does not parse"
done

echo "      - checking the backup copies the buckets inside Object Storage"
grep -Fq 'object-backup.sh' "$BACKUP" || fail "the backup must source the object-data library"
grep -Fq 'object_backup_copy' "$BACKUP" || fail "the backup must copy the object data"
copy_line="$(grep -n 'object_backup_copy' "$BACKUP" | head -1 | cut -d: -f1)"
stop_line="$(grep -n '^s3_gateway_stop$' "$BACKUP" | head -1 | cut -d: -f1)"
start_line="$(grep -n 's3_gateway_start ||' "$BACKUP" | head -1 | cut -d: -f1)"
[ -n "$copy_line" ] && [ -n "$stop_line" ] && [ -n "$start_line" ] &&
  [ "$stop_line" -lt "$copy_line" ] && [ "$copy_line" -lt "$start_line" ] ||
  fail "the objects must be copied in the gateway-stopped window"
if ! sed -n "$((copy_line - 12)),${copy_line}p" "$BACKUP" | grep -Fq 'if [ -n "${BACKUP_S3_BUCKET:-}" ]'; then
  fail "the object copy belongs to the off-site (Object Storage) backup only"
fi
# Inbuxa writes blobs directly and metadata to Postgres: it must stop before the
# database dump, so the dump and the blobs are one moment.
dump_line="$(grep -n 'pg_dumpall -U postgres' "$BACKUP" | head -1 | cut -d: -f1)"
inbuxa_stop_line="$(grep -n '^    inbuxa_stop_writer$' "$BACKUP" | head -1 | cut -d: -f1)"
[ -n "$dump_line" ] && [ -n "$inbuxa_stop_line" ] && [ "$inbuxa_stop_line" -lt "$dump_line" ] ||
  fail "Inbuxa must be stopped before the database dump, not after it"
grep -Fq 'inbuxa_start_writer' "$BACKUP" ||
  fail "the backup must restart Inbuxa after copying its blobs"
grep -Fq 'object_validate_inventory' "$LIB" && grep -Fq 'object_validate_inventory' "$RESTORE" ||
  fail "the restore must validate the snapshot's object inventory"
val_line="$(grep -n 'object_validate_inventory' "$RESTORE" | head -1 | cut -d: -f1)"
stop_writers_line="$(grep -n 'Stopping the writers' "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$val_line" ] && [ -n "$stop_writers_line" ] && [ "$val_line" -lt "$stop_writers_line" ] ||
  fail "the object inventory must be checked before any writer is stopped"
grep -Fq 'objects-inventory.json' "$BACKUP" || fail "the backup must write the object inventory"
grep -Fq 'inbuxa-stopped-scale' "$RESTORE" || fail "the restore must record Inbuxa's scale before stopping it"
grep -Fq 'env -u KUBECONFIG kubectl' "$RESTORE" ||
  fail "an in-cluster restore must not honour an ambient KUBECONFIG"
grep -Fq 'COMPLETE' "$BACKUP" || fail "the backup must write the completion marker"
grep -Fq 'Pruning incomplete' "$BACKUP" ||
  fail "an interrupted upload must be pruned, not count towards retention"
grep -Fq 's3api head-object' "$BACKUP" || fail "retention must ask whether a snapshot is complete"
grep -Fq 'UPLOADING' "$BACKUP" && grep -Fq 'UPLOADING' "$LIB" ||
  fail "an in-progress marker must tell an interrupted upload from a legacy snapshot"
grep -Fq 's3 mb' "$LIB" || fail "the restore must recreate a missing inventory bucket"
grep -Fq 'could not ask whether' "$BACKUP" || fail "a failed completeness lookup must fail, not prune"
grep -Fq 'object_validate_inventory' <(sed -n '/--verify/,/trap - EXIT/p' "$RESTORE") ||
  fail "the verify path must validate the snapshot's object data too"
# The copy is server-side (s3 cp --recursive s3:// s3://), never a local download:
# a download loses Content-Type and x-amz-meta-* and stages the whole store.
if grep -Eq 's3 sync [^|]*s3://[^ ]* *"\$\(dir|s3 sync --only-show-errors "s3://\$\{bucket\}"' "$LIB"; then
  fail "the object backup must not download objects to a volume"
fi
grep -Fq 's3 cp --recursive' "$LIB" || fail "the copy must be server-side (s3 cp --recursive)"
if grep -qE 's3 sync.*s3://\$\{bucket\}/"' "$LIB"; then
  fail "the object restore must upload unconditionally: sync skips same-size newer objects"
fi
if grep -Fq -- '--delete' "$LIB"; then
  fail "the object restore is additive on purpose: it must not delete bucket objects"
fi
# The snapshot's files are private; the object tree is not staged locally.
grep -Fq 'chmod 600 "$DEST"/*' "$BACKUP" ||
  fail "backup files must be 0600"

echo "      - checking a restore takes an s3:// source and puts the objects back"
grep -Fq 'object-backup.sh' "$RESTORE" || fail "the restore must source the object-data library"
grep -Fq 's3://*)' "$RESTORE" || fail "the restore must accept an s3:// source"
grep -Fq 'object_source_fetch' "$RESTORE" || fail "an s3:// source must be downloaded first"
grep -Fq 'AWS_ACCESS_KEY_ID' "$RESTORE" || fail "an s3:// source must refuse without its credentials"
grep -Fq 'object_source_cleanup' "$RESTORE" || fail "the downloaded snapshot must be cleaned up"
grep -Fq 'object_restore_copy' "$RESTORE" || fail "the restore must put the objects back"
grep -Fq 'KUBERNETES_SERVICE_HOST' "$RESTORE" ||
  fail "the restore must run in-cluster (the restore Job) as well as on a workstation"
grep -Fq 'TALOS_CLOUD_KUBECONFIG' "$RESTORE" ||
  fail "a remote restore from the workstation names its kubeconfig explicitly"
if grep -Eq '\$\{KUBECONFIG:-' "$RESTORE"; then
  fail "an ambient KUBECONFIG must not retarget a destructive restore"
fi
grep -Fq 'deployment/inbuxa' "$RESTORE" ||
  fail "the restore must stop Inbuxa, which writes the blobs bucket directly"

echo "      - exercising the copy against a stub aws"
SCRATCH="$(mktemp -d)"
cleanup() { rm -r "$SCRATCH"; }
trap cleanup EXIT
stub="$SCRATCH/bin"
mkdir -p "$stub"
cat >"$stub/aws" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${AWS_STUB_LOG}"
case "$*" in
  *"s3api head-bucket --bucket ${AWS_STUB_INBUXA}"*)
    if [ -n "${AWS_STUB_HEAD_ERR:-}" ]; then
      printf 'An error occurred (%s) when calling the HeadBucket operation\n' "${AWS_STUB_HEAD_ERR}" >&2
      exit 1
    fi
    exit 0
    ;;
  *"s3api head-bucket"*)
    printf 'An error occurred (404) when calling the HeadBucket operation: Not Found\n' >&2
    exit 1
    ;;
  *"s3api list-objects-v2"*)
    case "$*" in
      *KeyCount*) printf '%s\n' "${AWS_STUB_KEYCOUNT:-0}" ;;
      *) [ -n "${AWS_STUB_LIST:-}" ] && printf '%s\n' "${AWS_STUB_LIST}" ;;
    esac
    exit 0
    ;;
  *"s3api head-object"*)
    [ "${AWS_STUB_COMPLETE:-0}" = "1" ] || {
      printf 'An error occurred (404) when calling the HeadObject operation: Not Found\n' >&2
      exit 1
    }
    exit 0
    ;;
  *"s3 ls "*)
    [ "${AWS_STUB_LS_FAIL:-}" = "1" ] && exit 1
    args=("$@")
    for ((i = 0; i < ${#args[@]}; i++)); do
      if [ "${args[$i]}" = "ls" ]; then
        url="${args[$((i + 1))]}"
        url="${url%/}/"
        n="$(printf '%s' "${AWS_STUB_COUNTS:-{\}}" | jq -r --arg u "${url}" '.[$u] // 0')"
        j=0
        while [ "$j" -lt "$n" ]; do printf 'key\n'; j=$((j + 1)); done
        exit 0
      fi
    done
    exit 0
    ;;
  *"s3 cp "*)
    [ "${AWS_STUB_FAIL:-}" = "cp" ] && exit 1
    exit 0
    ;;
esac
exit 0
EOF
chmod +x "$stub/aws"

state="$SCRATCH/state"
mkdir -p "$state"
printf '%s\n' '{"version":1,"buckets":{"b1":{"id":"b1","name":"aaa-default"},"b2":{"id":"b2","name":"bbb-default"}},"keys":{}}' \
  >"$state/state.json"
tar czf "$SCRATCH/s3-gateway-state.tar" -C "$state" .

export PATH="$stub:$PATH" AWS_STUB_LOG="$SCRATCH/aws.log" AWS_STUB_INBUXA="talos-cloud-test-inbuxa-blobs"
export BACKUP_S3_ENDPOINT="s3.example" BACKUP_S3_REGION="test" TALOS_CLOUD_ENV="test"
: >"$AWS_STUB_LOG"

# shellcheck source=src/scripts/object-backup.sh
. "$LIB"

snapshot="s3://talos-cloud-test-backups/test/20261230T070456Z"
export AWS_STUB_COUNTS='{"s3://aaa-default/":2,"s3://bbb-default/":0,"s3://talos-cloud-test-inbuxa-blobs/":1}'
inv="$SCRATCH/objects-inventory.json"
object_backup_copy "$snapshot" "$SCRATCH/s3-gateway-state.tar" "$inv" ||
  fail "the object copy failed against the stub"
[ "$(jq -c . "$inv")" = '{"aaa-default":2,"bbb-default":0,"talos-cloud-test-inbuxa-blobs":1}' ] ||
  fail "the inventory must record every copied bucket with its object count, empty included"
for bucket in aaa-default bbb-default talos-cloud-test-inbuxa-blobs; do
  grep -Fq "s3 cp --recursive --only-show-errors s3://${bucket}/ ${snapshot}/objects/${bucket}/" "$AWS_STUB_LOG" ||
    fail "the copy must copy s3://${bucket}/ into ${snapshot}/objects/${bucket}/ server-side"
done
grep -Fq -- "--endpoint-url https://s3.example" "$AWS_STUB_LOG" &&
  grep -Fq -- "--region test" "$AWS_STUB_LOG" ||
  fail "the copy must use the environment's Object Storage endpoint and region"

if AWS_STUB_FAIL=cp object_backup_copy "$SCRATCH/snap2" "$SCRATCH/s3-gateway-state.tar" "$SCRATCH/inv2.json" >/dev/null 2>&1; then
  fail "a failed object copy must fail the backup"
fi
if AWS_STUB_HEAD_ERR=403 object_backup_copy "$SCRATCH/snap3" "$SCRATCH/s3-gateway-state.tar" "$SCRATCH/inv3.json" >/dev/null 2>&1; then
  fail "a head-bucket that could not answer must fail the backup, not read as absent"
fi
if (unset TALOS_CLOUD_ENV; object_backup_copy "$SCRATCH/snap4" "$SCRATCH/s3-gateway-state.tar" "$SCRATCH/inv4.json" >/dev/null 2>&1); then
  fail "the copy must refuse an unset TALOS_CLOUD_ENV: the Inbuxa bucket has no name"
fi
# The Inbuxa bucket is provisioned by the environment: missing it fails the backup.
if AWS_STUB_INBUXA="not-the-bucket" object_backup_copy "$SCRATCH/snap5" "$SCRATCH/s3-gateway-state.tar" "$SCRATCH/inv5.json" >/dev/null 2>&1; then
  fail "a missing Inbuxa bucket must fail the backup, not read as an empty snapshot"
fi
# A failed listing is a failed backup, never a zero count.
if AWS_STUB_LS_FAIL=1 object_backup_copy "$SCRATCH/snap6" "$SCRATCH/s3-gateway-state.tar" "$SCRATCH/inv6.json" >/dev/null 2>&1; then
  fail "a failed object listing must fail the backup"
fi

echo "      - exercising the restore against the stub"
: >"$AWS_STUB_LOG"
snapdir="$SCRATCH/snapdir"
mkdir -p "$snapdir/objects/aaa-default/sub"
printf 'obj\n' >"$snapdir/objects/aaa-default/sub/file.txt"
printf 'obj\n' >"$snapdir/objects/aaa-default/sub/file2.txt"
object_restore_copy "$snapdir" ||
  fail "the object restore failed against the stub"
grep -Fq "s3 cp --recursive --only-show-errors ${snapdir}/objects/aaa-default/ s3://aaa-default/" "$AWS_STUB_LOG" ||
  fail "a local snapshot's objects must be uploaded back to their bucket"
if grep -Fq -- '--delete' "$AWS_STUB_LOG"; then
  fail "the restore must not delete objects the bucket holds and the snapshot does not"
fi
if AWS_STUB_FAIL=cp object_restore_copy "$snapdir" >/dev/null 2>&1; then
  fail "a failed object restore must fail the restore"
fi

# From an s3:// snapshot the objects are copied server-side, keeping metadata.
: >"$AWS_STUB_LOG"
s3snap="s3://talos-cloud-prod-backups/prod/20261230T070456Z"
AWS_STUB_LIST="prod/20261230T070456Z/objects/aaa-default/" \
  object_restore_copy "$s3snap" >/dev/null ||
  fail "an s3:// snapshot must restore its objects server-side"
grep -Fq "s3 cp --recursive --only-show-errors s3://talos-cloud-prod-backups/prod/20261230T070456Z/objects/aaa-default/ s3://aaa-default/" "$AWS_STUB_LOG" ||
  fail "the s3:// restore must copy each objects/<bucket>/ prefix back server-side"
# With an inventory the restore only copies the buckets it names, and recreates
# a bucket that is missing (an empty bucket has no prefix to copy).
: >"$AWS_STUB_LOG"
printf '%s\n' '{"aaa-default":2,"bbb-default":0}' >"$SCRATCH/inv-restore.json"
if AWS_STUB_COMPLETE=1 AWS_STUB_LIST="prod/20261230T070456Z/objects/aaa-default/ prod/20261230T070456Z/objects/evil-bucket/" \
  object_validate_inventory "$s3snap" "$SCRATCH/inv-restore.json" >/dev/null 2>&1; then
  fail "a snapshot prefix for a bucket the inventory omits must be refused"
fi
: >"$AWS_STUB_LOG"
AWS_STUB_LIST="prod/20261230T070456Z/objects/aaa-default/" \
  object_restore_copy "$s3snap" "$SCRATCH/inv-restore.json" >/dev/null ||
  fail "a snapshot with an inventory must restore its validated buckets"
grep -Fq "s3 mb s3://aaa-default" "$AWS_STUB_LOG" &&
  grep -Fq "s3 mb s3://bbb-default" "$AWS_STUB_LOG" ||
  fail "every inventory bucket must be created when missing, empty ones included"
if grep -Fq "s3 sync" "$AWS_STUB_LOG"; then
  fail "the s3:// restore must cp unconditionally, not sync"
fi

echo "      - checking the inventory tells an empty bucket from a missing one"
printf '%s\n' '{"aaa-default":2,"bbb-default":0,"talos-cloud-test-inbuxa-blobs":1}' >"$SCRATCH/inv-check.json"
AWS_STUB_COMPLETE=1 AWS_STUB_COUNTS='{"s3://talos-cloud-prod-backups/prod/20261230T070456Z/objects/aaa-default/":2,"s3://talos-cloud-prod-backups/prod/20261230T070456Z/objects/bbb-default/":0,"s3://talos-cloud-prod-backups/prod/20261230T070456Z/objects/talos-cloud-test-inbuxa-blobs/":1}' \
  object_validate_inventory "$s3snap" "$SCRATCH/inv-check.json" ||
  fail "a complete snapshot (empty bucket included) must validate"
if AWS_STUB_COMPLETE=1 AWS_STUB_COUNTS='{"s3://talos-cloud-prod-backups/prod/20261230T070456Z/objects/aaa-default/":0,"s3://talos-cloud-prod-backups/prod/20261230T070456Z/objects/bbb-default/":0,"s3://talos-cloud-prod-backups/prod/20261230T070456Z/objects/talos-cloud-test-inbuxa-blobs/":1}' \
  object_validate_inventory "$s3snap" "$SCRATCH/inv-check.json" >/dev/null 2>&1; then
  fail "a snapshot missing a recorded bucket's objects must be refused"
fi
# No COMPLETE marker: an interrupted upload (objects present) is refused, while a
# legacy snapshot (no marker, no objects) restores as it is.
if AWS_STUB_COMPLETE=0 AWS_STUB_KEYCOUNT=1 object_validate_inventory "$s3snap" "$SCRATCH/none.json" >/dev/null 2>&1; then
  fail "a prefix with object data and no COMPLETE marker must be refused"
fi
if ! AWS_STUB_COMPLETE=0 AWS_STUB_KEYCOUNT=0 object_validate_inventory "$s3snap" "$SCRATCH/none.json"; then
  fail "a legacy snapshot (no marker, no objects) must validate"
fi
if AWS_STUB_COMPLETE=1 object_validate_inventory "$s3snap" "$SCRATCH/none.json" >/dev/null 2>&1; then
  fail "a COMPLETE snapshot without its inventory must be refused"
fi
# A local snapshot with the right counts validates too.
printf '%s\n' '{"aaa-default":2,"talos-cloud-test-inbuxa-blobs":0}' >"$SCRATCH/inv-local.json"
object_validate_inventory "$snapdir" "$SCRATCH/inv-local.json" ||
  fail "a local snapshot with the recorded objects must validate"
# A local snapshot directory outside the inventory is refused in the preflight too.
evildir="$SCRATCH/snapdir/objects/evil-bucket"
mkdir -p "$evildir"
printf 'x\n' >"$evildir/x.txt"
if object_validate_inventory "$snapdir" "$SCRATCH/inv-local.json" >/dev/null 2>&1; then
  fail "a local snapshot directory the inventory omits must be refused"
fi
rm -r "$evildir"
printf '%s\n' '{"aaa-default":3,"talos-cloud-test-inbuxa-blobs":0}' >"$SCRATCH/inv-bad.json"
if object_validate_inventory "$snapdir" "$SCRATCH/inv-bad.json" >/dev/null 2>&1; then
  fail "a local snapshot short of its recorded objects must be refused"
fi
# Without the environment name the Inbuxa bucket cannot be checked: refused.
if (unset TALOS_CLOUD_ENV; object_validate_inventory "$snapdir" "$SCRATCH/inv-check.json" >/dev/null 2>&1); then
  fail "an unset TALOS_CLOUD_ENV must refuse a new-format snapshot"
fi
# The Inbuxa blobs bucket is part of the inventory too.
printf '%s\n' '{"aaa-default":2}' >"$SCRATCH/inv-no-inbuxa.json"
if object_validate_inventory "$snapdir" "$SCRATCH/inv-no-inbuxa.json" >/dev/null 2>&1; then
  fail "an inventory omitting the Inbuxa blobs bucket must be refused"
fi
# The inventory must name every bucket the gateway state names.
snapstate="$SCRATCH/statefor-restore"
mkdir -p "$snapstate"
cp "$SCRATCH/s3-gateway-state.tar" "$snapstate/s3-gateway-state.tar"
printf '%s\n' '{"aaa-default":2}' >"$SCRATCH/inv-partial.json"
if object_validate_inventory "$snapdir" "$SCRATCH/inv-partial.json" "" "$snapstate/s3-gateway-state.tar" >/dev/null 2>&1; then
  fail "an inventory omitting a gateway-state bucket must be refused"
fi
printf '%s\n' '{"aaa-default":2,"bbb-default":0,"talos-cloud-test-inbuxa-blobs":0}' >"$SCRATCH/inv-full.json"
object_validate_inventory "$snapdir" "$SCRATCH/inv-full.json" "" "$snapstate/s3-gateway-state.tar" ||
  fail "an inventory naming every gateway-state bucket must validate"
# A manifest that records objects without an inventory is refused on a local snapshot.
printf 'objects: the member buckets\n' >"$SCRATCH/manifest-objects"
if object_validate_inventory "$snapdir" "$SCRATCH/none.json" "$SCRATCH/manifest-objects" >/dev/null 2>&1; then
  fail "a snapshot recording objects but carrying no inventory must be refused"
fi
printf '{"aaa-default":-1}' >"$SCRATCH/inv-neg.json"
if object_validate_inventory "$snapdir" "$SCRATCH/inv-neg.json" >/dev/null 2>&1; then
  fail "a malformed inventory must be refused"
fi
printf 'not-json' >"$SCRATCH/inv-badjson.json"
if object_validate_inventory "$snapdir" "$SCRATCH/inv-badjson.json" >/dev/null 2>&1; then
  fail "an unreadable inventory must be refused"
fi
if AWS_STUB_COMPLETE=1 AWS_STUB_LS_FAIL=1 object_validate_inventory "$s3snap" "$SCRATCH/inv-check.json" >/dev/null 2>&1; then
  fail "a failed object listing must fail the validation"
fi

# The fetched snapshot never pulls the objects locally.
: >"$AWS_STUB_LOG"
fetched="$SCRATCH/fetched"
mkdir -p "$fetched"
object_source_fetch "s3://talos-cloud-prod-backups/prod/20261230T070456Z/" "$fetched" ||
  fail "an s3:// source must download into the local directory"
grep -Fq "s3 sync --only-show-errors --exclude objects/* s3://talos-cloud-prod-backups/prod/20261230T070456Z ${fetched}" "$AWS_STUB_LOG" ||
  fail "the fetch must download the snapshot files and skip the objects"
SOURCE_FETCHED="$fetched"
object_source_cleanup
[ ! -e "$fetched" ] || fail "the downloaded snapshot must be removed after the run"

echo "    object-data backup and restore are valid"
