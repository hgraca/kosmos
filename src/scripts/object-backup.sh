#!/usr/bin/env bash
# Sourced, never executed: the object data in the environment's Object Storage —
# every member bucket the S3 gateway records, plus the Inbuxa blobs bucket.
# backup.sh copies it into the snapshot and restore.sh puts it back; both are
# server-side copies within the same Object Storage account (aws s3 cp
# --recursive s3://… s3://…), so object metadata (Content-Type, x-amz-meta-*)
# travels unchanged and nothing is staged on a volume.
#
# The snapshot keeps the objects under objects/<bucket>/, so the bucket name
# travels with them and a restore needs no state to know where they belong.
# The credentials are the environment's S3 key (AWS_ACCESS_KEY_ID /
# AWS_SECRET_ACCESS_KEY, the backup-s3 Secret in-cluster).
OBJECT_S3_ENDPOINT="${BACKUP_S3_ENDPOINT:-nbg1.your-objectstorage.com}"
OBJECT_S3_REGION="${BACKUP_S3_REGION:-nbg1}"

object_aws() { # <aws args...>
    aws --endpoint-url "https://${OBJECT_S3_ENDPOINT}" --region "${OBJECT_S3_REGION}" "$@"
}

object_count_s3() { # <s3 url>; objects under the prefix; a failed listing is a failure
    local out
    out="$(set -o pipefail
        object_aws s3 ls "${1%/}/" --recursive 2>/dev/null | awk 'END { print NR }')" || return 1
    printf '%s\n' "${out:-0}"
}

object_backup_copy() { # <snapshot s3 url> <gateway state tar> <inventory file>
    local snapshot="${1%/}" state_tar="$2" inventory="$3" state bucket names probe inv="{}" count
    [ -n "${TALOS_CLOUD_ENV:-}" ] || {
        printf 'FATAL: TALOS_CLOUD_ENV is not set; the Inbuxa blobs bucket cannot be named\n' >&2
        return 1
    }
    [ -s "$state_tar" ] || return 1
    state="$(mktemp -d)"
    if ! tar xzf "$state_tar" -C "$state" 2>/dev/null; then
        rm -r "$state"
        return 1
    fi
    # A fresh gateway stores no buckets and may hold no state.json yet: an
    # absent file is an empty set, an unreadable one is a failure.
    if [ -f "$state/state.json" ]; then
        if ! jq -e '(.buckets | type) == "object" and (.keys | type) == "object"' "$state/state.json" >/dev/null 2>&1; then
            rm -r "$state"
            return 1
        fi
        names="$(jq -r '.buckets // {} | to_entries[] | .value.name // empty' "$state/state.json" 2>/dev/null)" || {
            rm -r "$state"
            return 1
        }
    else
        names=""
    fi
    rm -r "$state"
    while IFS= read -r bucket; do
        case "${bucket}" in
            '' | */*) continue ;;
        esac
        object_aws s3 cp --recursive --only-show-errors "s3://${bucket}/" \
            "${snapshot}/objects/${bucket}/" || return 1
        count="$(object_count_s3 "s3://${bucket}")" || return 1
        inv="$(jq -nc --argjson cur "${inv}" --arg b "${bucket}" --argjson n "${count:-0}" \
            '$cur + {($b): $n}')" || return 1
    done <<<"${names}"
    bucket="talos-cloud-${TALOS_CLOUD_ENV}-inbuxa-blobs"
    # The environment provisions the blobs bucket: a missing or unreadable one
    # is a failed backup, never a snapshot that reads as complete without it.
    if ! probe="$(object_aws s3api head-bucket --bucket "${bucket}" 2>&1)"; then
        printf 'FATAL: %s is not reachable: %s\n' "${bucket}" "${probe}" >&2
        return 1
    fi
    object_aws s3 cp --recursive --only-show-errors "s3://${bucket}/" \
        "${snapshot}/objects/${bucket}/" || return 1
    count="$(object_count_s3 "s3://${bucket}")" || return 1
    inv="$(jq -nc --argjson cur "${inv}" --arg b "${bucket}" --argjson n "${count:-0}" \
        '$cur + {($b): $n}')" || return 1
    # The inventory is what tells an empty bucket from one whose data was lost:
    # every bucket the backup copied, with the object count it held.
    printf '%s\n' "${inv}" >"${inventory}" || return 1
    return 0
}

# Checks the snapshot carries what its inventory recorded, before anything is
# written. A snapshot with no inventory (older) is accepted as it is.
object_restore_copy() { # <snapshot source: s3://…/stamp or local dir> [inventory file]
    local source="${1%/}" inventory="${2:-}" bucket dir rest bucketroot path prefixes prefix keys raw
    keys=""
    if [ -n "${inventory}" ] && [ -s "${inventory}" ]; then
        keys="$(jq -r 'keys[]' "${inventory}")" || return 1
    fi
    # Every bucket the inventory names exists again before any object is copied
    # into it — a missing populated bucket would fail mid-restore, an empty one
    # has no prefix to enumerate at all.
    if [ -n "${keys}" ]; then
        while IFS= read -r bucket; do
            [ -n "${bucket}" ] || continue
            if ! object_aws s3api head-bucket --bucket "${bucket}" >/dev/null 2>&1; then
                object_aws s3 mb "s3://${bucket}" >/dev/null || return 1
            fi
        done <<<"${keys}"
    fi
    if [ -d "${source}/objects" ]; then
        for dir in "${source}/objects"/*; do
            [ -d "${dir}" ] || continue
            bucket="$(basename "${dir}")"
            object_aws s3 cp --recursive --only-show-errors "${dir%/}/" "s3://${bucket}/" || return 1
        done
        return 0
    fi
    case "${source}" in
        s3://*)
            rest="${source#s3://}"
            bucketroot="${rest%%/*}"
            path="${rest#*/}"
            raw="$(object_aws s3api list-objects-v2 --bucket "${bucketroot}" \
                --prefix "${path}/objects/" --delimiter / \
                --query 'CommonPrefixes[].Prefix' --output text 2>/dev/null)" || return 1
            prefixes="$(printf '%s\n' "${raw}" | tr '\t' '\n' | grep -v '^None$' || true)"
            while IFS= read -r prefix; do
                [ -n "${prefix}" ] || continue
                bucket="${prefix#"${path}/objects/"}"
                bucket="${bucket%/}"
                [ -n "${bucket}" ] || continue
                object_aws s3 cp --recursive --only-show-errors "s3://${bucketroot}/${prefix}" \
                    "s3://${bucket}/" || return 1
            done <<<"${prefixes}"
            ;;
    esac
    return 0
}

object_validate_inventory() { # <source> <inventory file> [manifest file] [gateway state tar]
    local source="${1%/}" inventory="${2:-}" manifest="${3:-}" state_tar="${4:-}"
    local bucket expected actual rest bucketroot path pairs complete=no legacy=no new_format=no obj_count state_keys key probe state_file up_probe
    # An s3 snapshot is complete only with its COMPLETE marker, written after the
    # upload. Without it, a prefix holding object data is an interrupted upload;
    # a legacy snapshot has neither marker nor objects.
    case "${source}" in
        s3://*)
            rest="${source#s3://}"
            bucketroot="${rest%%/*}"
            path="${rest#*/}"
            if probe="$(object_aws s3api head-object --bucket "${bucketroot}" --key "${path}/COMPLETE" 2>&1)"; then
                complete=yes
            else
                case "${probe}" in
                    *404* | *NotFound* | *NoSuchKey*) ;;
                    *)
                        printf 'FATAL: could not ask whether the snapshot is complete: %s\n' "${probe}" >&2
                        return 1
                        ;;
                esac
                # Unmarked prefix: new-format metadata (inventory or the MANIFEST's
                # objects line, both downloaded beside it) means an interrupted
                # upload; neither means a legacy snapshot.
                new_format=no
                [ -n "${inventory}" ] && [ -s "${inventory}" ] && new_format=yes
                if up_probe="$(object_aws s3api head-object --bucket "${bucketroot}" \
                    --key "${path}/UPLOADING" 2>&1 >/dev/null)"; then
                    new_format=yes
                else
                    case "${up_probe}" in
                        *404* | *NotFound* | *NoSuchKey*) ;;
                        *)
                            printf 'FATAL: could not ask whether the snapshot is uploading: %s\n' "${up_probe}" >&2
                            return 1
                            ;;
                    esac
                fi
                if [ -n "${manifest}" ] && [ -s "${manifest}" ] && grep -q '^objects: ' "${manifest}"; then
                    new_format=yes
                fi
                if [ "${new_format}" = yes ]; then
                    printf 'FATAL: the snapshot is new-format but carries no COMPLETE marker; the upload was interrupted\n' >&2
                    return 1
                fi
                obj_count="$(object_aws s3api list-objects-v2 --bucket "${bucketroot}" \
                    --prefix "${path}/objects/" --max-keys 1 --query 'KeyCount' --output text 2>/dev/null)" || {
                    printf 'FATAL: could not list the snapshot object prefixes\n' >&2
                    return 1
                }
                case "${obj_count}" in
                    0 | None | '') legacy=yes ;;
                    *)
                        printf 'FATAL: the snapshot holds object data but no COMPLETE marker; the upload was interrupted\n' >&2
                        return 1
                        ;;
                esac
            fi
            ;;
    esac
    [ "${legacy}" = yes ] && return 0
    if [ -z "${inventory}" ] || [ ! -s "${inventory}" ]; then
        if [ "${complete}" = yes ]; then
            printf 'FATAL: a complete snapshot carries no object inventory; refusing to restore it\n' >&2
            return 1
        fi
        # An objects tree with no inventory would be copied with no allowlist.
        if [ -d "${source}/objects" ]; then
            printf 'FATAL: the snapshot carries an objects tree with no inventory; refusing to restore it\n' >&2
            return 1
        fi
        # A snapshot whose MANIFEST records objects must carry its inventory; an
        # older snapshot without that line restores as it is.
        [ -n "${manifest}" ] && [ -s "${manifest}" ] || return 0
        if grep -q '^objects: ' "${manifest}"; then
            printf 'FATAL: the snapshot records object data but carries no inventory; refusing to restore it\n' >&2
            return 1
        fi
        return 0
    fi
    jq -e 'type == "object" and all(.[]; type == "number" and . >= 0 and (. == floor))' \
        "${inventory}" >/dev/null 2>&1 || {
        printf 'FATAL: the object inventory is not a bucket-to-count map\n' >&2
        return 1
    }
    # The environment's Inbuxa blobs bucket is part of the object data too: the
    # restore must know which environment it targets before accepting the inventory.
    if [ -z "${TALOS_CLOUD_ENV:-}" ]; then
        printf 'FATAL: TALOS_CLOUD_ENV is not set; it names the Inbuxa blobs bucket the inventory must carry\n' >&2
        return 1
    fi
    jq -e --arg b "talos-cloud-${TALOS_CLOUD_ENV}-inbuxa-blobs" 'has($b)' "${inventory}" >/dev/null 2>&1 || {
        printf 'FATAL: the object inventory omits the Inbuxa blobs bucket\n' >&2
        return 1
    }
    # Every member bucket the gateway state names must be in the inventory: a
    # bucket dropped from it is data the restore would silently skip.
    if [ -n "${state_tar}" ]; then
        [ -s "${state_tar}" ] || {
            printf 'FATAL: the snapshot gateway state archive is missing or empty\n' >&2
            return 1
        }
        state_file="$(mktemp)"
        if tar xzf "${state_tar}" -O ./state.json >"${state_file}" 2>/dev/null ||
            tar xzf "${state_tar}" -O state.json >"${state_file}" 2>/dev/null; then
            if ! jq -e '(.buckets | type) == "object" and (.keys | type) == "object"' "${state_file}" >/dev/null 2>&1; then
                rm -f "${state_file}"
                printf 'FATAL: the snapshot gateway state holds no readable bucket map\n' >&2
                return 1
            fi
            state_keys="$(jq -r '.buckets // {} | to_entries[] | .value.name // empty' "${state_file}")" || {
                rm -f "${state_file}"
                printf 'FATAL: the snapshot gateway state could not be read\n' >&2
                return 1
            }
        else
            # A fresh gateway stores no buckets and may hold no state.json yet.
            if ! tar tzf "${state_tar}" >/dev/null 2>&1; then
                rm -f "${state_file}"
                printf 'FATAL: the snapshot gateway state archive is damaged\n' >&2
                return 1
            fi
            state_keys=""
        fi
        rm -f "${state_file}"
        while IFS= read -r key; do
            [ -n "${key}" ] || continue
            jq -e --arg b "${key}" 'has($b)' "${inventory}" >/dev/null 2>&1 || {
                printf 'FATAL: the inventory omits %s, a bucket the gateway state names\n' "${key}" >&2
                return 1
            }
        done <<<"${state_keys}"
        # Nothing outside the gateway's buckets and the Inbuxa one may be written.
        while IFS= read -r key; do
            [ -n "${key}" ] || continue
            if [ "${key}" = "talos-cloud-${TALOS_CLOUD_ENV}-inbuxa-blobs" ]; then continue; fi
            if ! grep -qxF -- "${key}" <<<"${state_keys}"; then
                printf 'FATAL: the inventory names %s, which the gateway state does not\n' "${key}" >&2
                return 1
            fi
        done <<<"$(jq -r 'keys[]' "${inventory}")"
    fi
    # Every prefix or directory the snapshot carries must be a bucket the
    # inventory names: checked here, read-only, before anything is written.
    if [ -d "${source}/objects" ]; then
        for key in "${source}/objects"/*; do
            [ -d "${key}" ] || continue
            bucket="$(basename "${key}")"
            jq -e --arg b "${bucket}" 'has($b)' "${inventory}" >/dev/null 2>&1 || {
                printf 'FATAL: the snapshot carries objects for %s, a bucket its inventory does not name\n' "${bucket}" >&2
                return 1
            }
        done
    else
        case "${source}" in
            s3://*)
                rest="${source#s3://}"
                bucketroot="${rest%%/*}"
                path="${rest#*/}"
                state_keys="$(object_aws s3api list-objects-v2 --bucket "${bucketroot}" \
                    --prefix "${path}/objects/" --delimiter / \
                    --query 'CommonPrefixes[].Prefix' --output text 2>/dev/null | tr '\t' '\n')" || {
                    printf 'FATAL: could not list the snapshot object prefixes\n' >&2
                    return 1
                }
                while IFS= read -r key; do
                    [ -n "${key}" ] || continue
                    [ "${key}" = None ] && continue
                    bucket="${key#"${path}/objects/"}"
                    bucket="${bucket%/}"
                    [ -n "${bucket}" ] || continue
                    jq -e --arg b "${bucket}" 'has($b)' "${inventory}" >/dev/null 2>&1 || {
                        printf 'FATAL: the snapshot carries objects for %s, a bucket its inventory does not name\n' "${bucket}" >&2
                        return 1
                    }
                done <<<"${state_keys}"
                ;;
        esac
    fi
    pairs="$(jq -r 'to_entries[] | "\(.key)\t\(.value)"' "${inventory}")" || {
        printf 'FATAL: the object inventory could not be read\n' >&2
        return 1
    }
    while IFS=$'\t' read -r bucket expected; do
        [ -n "${bucket}" ] || continue
        case "${source}" in
            s3://*)
                actual="$(object_count_s3 "s3://${bucketroot}/${path}/objects/${bucket}")" || {
                    printf 'FATAL: could not count the snapshot objects for %s\n' "${bucket}" >&2
                    return 1
                }
                ;;
            *)
                actual="$(find "${source}/objects/${bucket}" -type f 2>/dev/null | grep -c . || true)"
                ;;
        esac
        if [ "${actual:-0}" != "${expected}" ]; then
            printf 'FATAL: the snapshot records %s objects for %s but carries %s; refusing to restore it\n' \
                "${expected}" "${bucket}" "${actual:-0}" >&2
            return 1
        fi
    done <<<"${pairs}"
    return 0
}

# Downloads the snapshot's files (never the objects/ tree: those are copied
# server-side by object_restore_copy) so every step sees the same directory.
object_source_fetch() { # <s3://…/stamp/> <local dir>
    object_aws s3 sync --only-show-errors --exclude "objects/*" "${1%/}" "$2"
}

object_source_cleanup() {
    if [ -n "${SOURCE_FETCHED:-}" ] && [ -d "${SOURCE_FETCHED}" ]; then
        rm -r "${SOURCE_FETCHED}" 2>/dev/null || true
    fi
}
