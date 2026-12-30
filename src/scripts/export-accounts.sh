#!/usr/bin/env bash
# Builds the queued member data exports.

export_fail() {
    printf 'ERROR: %s\n' "$1" >&2
    exit 1
}

export_valid_slug() {
    local slug="$1"
    [[ "${slug}" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] && [ "${#slug}" -le 58 ]
}

export_valid_login() {
    local login="$1"
    local part="${login%%@*}"
    [[ "${part}" =~ ^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$ ]]
}

export_write_result() { # <file> <status> <error> <readyAt>
    local file="$1" status="$2" error="${3:-}" ready_at="${4:-}"
    local tmp="${file}.$$.tmp"
    if [ "${status}" = "failed" ]; then
        jq --arg s "${status}" --arg e "${error}" \
            '.status = $s | .error = $e | del(.readyAt)' "${file}" > "${tmp}" || return 1
    elif [ -n "${ready_at}" ]; then
        jq --arg s "${status}" --arg e "${error}" --argjson r "${ready_at}" \
            '.status = $s | .readyAt = $r | if $e == "" then del(.error) else .error = $e end' \
            "${file}" > "${tmp}" || return 1
    else
        jq --arg s "${status}" '.status = $s | del(.error, .readyAt)' "${file}" > "${tmp}" || return 1
    fi
    mv "${tmp}" "${file}"
}

export_init_result() { # <request_file> <result_file> <status>
    local request_file="$1" result_file="$2" status="$3"
    mkdir -p "$(dirname "${result_file}")"
    local tmp="${result_file}.$$.tmp"
    jq --arg s "${status}" '{requestId, slug, login, subject, status: $s}' "${request_file}" > "${tmp}" &&
        mv "${tmp}" "${result_file}"
}

export_budget() { # <stage> <extra bytes>
    local stage="$1" extra="${2:-0}" max="${EXPORT_MAX_BYTES:-1073741824}"
    local used avail
    used="$(du -sk "${stage}" 2>/dev/null | awk '{print $1 * 1024}')" ||
        export_fail "could not measure the export staging area"
    [ -n "${used}" ] || export_fail "could not measure the export staging area"
    if [ $((used + extra)) -gt "${max}" ]; then
        export_fail "the export exceeds the ${max}-byte size limit"
    fi
    avail="$(df -Pk "${stage}" 2>/dev/null | awk 'NR == 2 {print $4}')" ||
        export_fail "could not read the free space for the export"
    if [ -n "${avail}" ] && [ $((avail * 1024)) -lt $((used + extra + 268435456)) ]; then
        export_fail "not enough shared space for the export archive"
    fi
}

export_zip_room() { # <stage>
    local stage="$1" used avail
    used="$(du -sk "${stage}" 2>/dev/null | awk '{print $1 * 1024}')" ||
        export_fail "could not measure the export staging area"
    [ -n "${used}" ] || export_fail "could not measure the export staging area"
    avail="$(df -Pk "${stage}" 2>/dev/null | awk 'NR == 2 {print $4}')" ||
        export_fail "could not read the free space for the archive"
    if [ -n "${avail}" ] && [ $((avail * 1024)) -lt $((2 * used + 268435456)) ]; then
        export_fail "not enough shared space to build the export archive"
    fi
}

# The shared export volume has two writers — this builder and the backup
# download runner — so each takes this one lock around its room check and the
# write: two archives that both see enough free space would both write and eat
# the headroom the room check reserved.
export_archive_lock() { # <export_dir> -> <export_dir>/.archive-space.lock
    # The same path the backup download runner locks: both writers of the
    # shared export volume serialise "check room, then write" on it.
    # BusyBox flock (the seeder image) has no -w; the lock is blocking, and
    # the critical section is a local copy of one bound-sized archive.
    exec 9>"${1}/.archive-space.lock" || return 1
    flock 9 || {
        exec 9>&-
        return 1
    }
}

export_archive_room() { # <archives_dir> <bytes>
    local dir="$1" bytes="$2" avail
    avail="$(df -Pk "${dir}" 2>/dev/null | awk 'NR == 2 {print $4}')" ||
        export_fail "could not read the free space for the archive"
    if [ -n "${avail}" ] && [ $((avail * 1024)) -lt $((bytes + 268435456)) ]; then
        export_fail "not enough shared space for the export archive"
    fi
}

export_cleanup() {
    local export_dir="$1"
    local now now_ms ttl_ms ttl_s changed status ready_at slug request_id
    local archive result_file
    now="$(date +%s)"
    now_ms="$((now * 1000))"
    ttl_ms=$((24 * 60 * 60 * 1000))
    ttl_s=86400
    local request_file archive_file work_entry

    for archive_file in "${export_dir}/archives"/*.part; do
        [ -e "${archive_file}" ] || continue
        rm -f "${archive_file}"
    done
    for archive_file in "${export_dir}/archives"/*.downloading; do
        [ -e "${archive_file}" ] || continue
        changed="$(stat -c %Y "${archive_file}" 2>/dev/null || echo "${now}")"
        if [ $((now - changed)) -ge 3600 ]; then
            rm -f "${archive_file}"
        fi
    done
    for work_entry in "${export_dir}/work"/*; do
        [ -e "${work_entry}" ] || continue
        rm -rf "${work_entry}"
    done

    local -A active_ids=() active_archives=()
    for request_file in "${export_dir}/requests"/*.json; do
        [ -e "${request_file}" ] || continue
        slug="$(jq -r '.slug // empty' "${request_file}" 2>/dev/null || true)"
        request_id="$(jq -r '.requestId // empty' "${request_file}" 2>/dev/null || true)"
        changed="$(stat -c %Y "${request_file}" 2>/dev/null || echo "${now}")"
        # TTL applies before validation so a malformed or partially written
        # request cannot survive the retention bound forever.
        if [ $((now - changed)) -ge "${ttl_s}" ]; then
            if export_valid_slug "${slug}" && [[ "${request_id}" =~ ^[0-9a-f]{16,64}$ ]]; then
                rm -f "${export_dir}/archives/${slug}-${request_id}.zip" \
                    "${export_dir}/results/${request_id}.json" "${request_file}" ||
                    echo "WARN: could not remove expired export files for ${request_id}" >&2
            else
                rm -f "${request_file}" ||
                    echo "WARN: could not remove expired export request ${request_file}" >&2
            fi
            continue
        fi
        if ! export_valid_slug "${slug}" || ! [[ "${request_id}" =~ ^[0-9a-f]{16,64}$ ]]; then
            continue
        fi
        archive="${export_dir}/archives/${slug}-${request_id}.zip"
        result_file="${export_dir}/results/${request_id}.json"
        status="$(jq -r '.status // empty' "${result_file}" 2>/dev/null || true)"
        if [ "${status}" = "ready" ]; then
            ready_at="$(jq -r '.readyAt // empty' "${result_file}" 2>/dev/null || true)"
            if [ -z "${ready_at}" ]; then
                ready_at="$(( $(stat -c %Y "${archive}" 2>/dev/null || echo 0) * 1000 ))"
            fi
            if [ "${ready_at}" = "0" ] || [ $((now_ms - ready_at)) -ge "${ttl_ms}" ]; then
                rm -f "${archive}" "${result_file}" "${request_file}" ||
                    echo "WARN: could not remove expired export files for ${request_id}" >&2
                continue
            fi
        fi
        active_ids["${request_id}"]=1
        active_archives["${slug}-${request_id}.zip"]=1
    done

    for archive_file in "${export_dir}/archives"/*.zip; do
        [ -e "${archive_file}" ] || continue
        slug="$(basename "${archive_file}")"
        [ -n "${active_archives[$slug]:-}" ] && continue
        rm -f "${archive_file}"
    done
    for result_file in "${export_dir}/results"/*.json; do
        [ -e "${result_file}" ] || continue
        request_id="$(basename "${result_file}" .json)"
        [ -n "${active_ids[$request_id]:-}" ] && continue
        rm -f "${result_file}"
    done
}

export_cleanup_storage_keys() { # <export_dir>
    local keys_dir="${1}/keys" marker id
    for marker in "${keys_dir}"/*; do
        [ -e "${marker}" ] || continue
        id="$(basename "${marker}")"
        if gateway_admin DeleteKey "$(jq -nc --arg id "${id}" '{id: $id}')" >/dev/null 2>&1; then
            rm -f "${marker}"
        elif gateway_list_keys 2>/dev/null |
            jq -e --arg id "${id}" 'any(.[]; .accessKeyId == $id)' >/dev/null 2>&1; then
            echo "WARN: could not delete stale export key ${id}" >&2
        else
            rm -f "${marker}"
        fi
    done
}

export_cleanup_nextcloud_tmp() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get deployment nextcloud >/dev/null 2>&1 || return 0
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -c nextcloud deployment/nextcloud -- \
        sh -c 'rm -rf /tmp/talos-cloud-export-* /tmp/talos-cloud-mail-*' >/dev/null 2>&1 ||
        echo "WARN: could not clear stale export temp files" >&2
}

export_account_json() { # <out> <login> <subject>
    local out="$1" login="$2" subject="$3"
    if [ -z "${KADMIN_TOKEN:-}" ] || ! declare -F kc >/dev/null 2>&1; then
        export_fail "the identity provider is not reachable"
    fi
    local encoded users id user groups
    encoded="$(jq -rn --arg v "${login}" '$v | @uri')"
    users="$(kc "${KADMIN}/users?username=${encoded}&exact=true")" ||
        export_fail "could not read the account from Keycloak"
    id="$(jq -r '.[0].id // empty' <<<"${users}" 2>/dev/null || true)"
    [ -n "${id}" ] || export_fail "the account does not exist in the realm"
    [ "${id}" = "${subject}" ] || export_fail "the account does not match the export request"
    user="$(kc "${KADMIN}/users/${id}")" ||
        export_fail "could not read the account from Keycloak"
    groups="$(kc "${KADMIN}/users/${id}/groups")" ||
        export_fail "could not read the account's groups"
    local accept_dir accept_file accept_version accept_at tester_json account_email esc_login esc_email
    accept_dir="${ACCEPTANCE_DIR:-$(dirname "${EXPORT_DIR:-/data/export}")/acceptances}"
    accept_file="${accept_dir}/$(printf '%s' "${login}" | sha256sum | cut -d' ' -f1).json"
    accept_version=""
    accept_at=""
    if [ -f "${accept_file}" ]; then
        if ! jq -e 'type == "object" and (.termsVersion | type == "string" and length > 0) and (.acceptedAt | type == "string" and length > 0)' \
            "${accept_file}" >/dev/null 2>&1; then
            export_fail "the acceptance record for ${login} is malformed or unreadable"
        fi
        accept_version="$(jq -r '.termsVersion' "${accept_file}" 2>/dev/null)" ||
            export_fail "the acceptance record for ${login} is unreadable"
        accept_at="$(jq -r '.acceptedAt' "${accept_file}" 2>/dev/null)" ||
            export_fail "the acceptance record for ${login} cannot be read"
    fi
    account_email="$(jq -r '.email // empty' <<<"${user}" 2>/dev/null || true)"
    esc_login="$(printf '%s' "${login}" | sed "s/'/''/g")"
    esc_email="$(printf '%s' "${account_email}" | sed "s/'/''/g")"
    if ! tester_table="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i statefulset/postgresql -- \
        psql -U postgres -d "${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}" -tAc \
        "SELECT to_regclass('public.tester_signups') IS NOT NULL" 2>/dev/null)"; then
        export_fail "could not inspect the tester sign-up table"
    fi
    case "${tester_table}" in
        t)
            if ! tester_json="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i statefulset/postgresql -- \
                psql -U postgres -d "${TALOS_CLOUD_CORE_POSTGRESQL_DATABASE:-talos-cloud-core}" -tAc \
                "SELECT coalesce(json_agg(t), '[]'::json) FROM (SELECT email, created_at, consent_at, consent_version FROM tester_signups WHERE lower(email) IN (lower('${esc_login}'), lower('${esc_email}'))) t" 2>/dev/null)"; then
                export_fail "could not read the tester sign-up records"
            fi
            ;;
        f) tester_json="[]" ;;
        *) export_fail "the tester sign-up table check returned nothing" ;;
    esac
    [ -n "${tester_json}" ] || export_fail "the tester sign-up query returned nothing"
    printf '%s' "${tester_json}" | jq -e 'type == "array"' >/dev/null 2>&1 ||
        export_fail "the tester sign-up records are not readable"
    jq -n --argjson user "${user}" --argjson groups "${groups}" \
        --argjson exportedAt "$(date +%s)" \
        --arg termsVersion "${accept_version}" --arg termsAcceptedAt "${accept_at}" \
        --argjson testerSignups "${tester_json}" '
        {
          exportedAt: $exportedAt,
          username: $user.username,
          email: ($user.email // ""),
          firstName: ($user.firstName // ""),
          lastName: ($user.lastName // ""),
          enabled: ($user.enabled // false),
          createdTimestamp: ($user.createdTimestamp // null),
          requiredActions: ($user.requiredActions // []),
          groups: [($groups // [])[] | .name],
          termsVersion: $termsVersion,
          termsAcceptedAt: $termsAcceptedAt,
          testerSignups: $testerSignups
        }' > "${out}" || export_fail "could not write account.json"
}

export_website_bundle() { # <out> <login>
    local out="$1" login="$2"
    local forge_user="${login%@*}"
    local mirror="${out}.mirror"
    local token="${READ_TOKEN:-${TOKEN}}"
    local clean_url="${FORGEJO_URL%/}/${forge_user}/site.git"
    local url="https://seed-bootstrap:${token}@${clean_url#https://}"
    rm -rf "${mirror}"
    if ! git clone --quiet --mirror "${url}" "${mirror}" >/dev/null 2>&1; then
        rm -rf "${mirror}"
        export_fail "could not read the ${forge_user}/site repository"
    fi
    git -C "${mirror}" remote set-url origin "${clean_url}" >/dev/null 2>&1 || true
    if ! git -C "${mirror}" bundle create "${out}" --all >/dev/null 2>&1; then
        rm -rf "${mirror}"
        export_fail "could not bundle the ${forge_user}/site repository"
    fi
    rm -rf "${mirror}"
}

export_nextcloud_data() { # <out> <login>
    local out="$1" login="$2"
    local slug
    slug="$(slugify_name "${login%@*}")"
    local tmp="/tmp/talos-cloud-export-${slug}-$$"
    local nc=( "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -c nextcloud deployment/nextcloud -- )

    if ! "${nc[@]}" runuser -u www-data -- sh -c 'set -eu; umask 077; rm -rf "$1"; mkdir -p "$1"' sh "${tmp}" >/dev/null 2>&1; then
        export_fail "could not prepare the Nextcloud export folder"
    fi
    # tables export fails with an empty WHERE;
    # mail accounts are exported over IMAP.
    local nc_types="account,calendar-app,cospend,calendar,contacts,deck,trashbin,forms,passwords,files"
    if ! nextcloud_occ user:export --types="${nc_types}" "${login}" "${tmp}" >/dev/null 2>&1; then
        "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
        export_fail "Nextcloud could not export ${login}"
    fi
    local exported
    exported="$("${nc[@]}" sh -c 'ls -1 "$1"/*.zip 2>/dev/null | head -1' sh "${tmp}" 2>/dev/null || true)"
    if [ -z "${exported}" ]; then
        "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
        export_fail "Nextcloud produced no export archive"
    fi
    mkdir -p "${out}"
    if ! "${nc[@]}" cat "${exported}" > "${out}/nextcloud.zip.tmp"; then
        "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
        rm -f "${out}/nextcloud.zip.tmp"
        export_fail "could not read the Nextcloud export"
    fi
    "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
    if ! unzip -q "${out}/nextcloud.zip.tmp" -d "${out}" >/dev/null 2>&1; then
        rm -f "${out}/nextcloud.zip.tmp"
        export_fail "the Nextcloud export archive could not be opened"
    fi
    rm -f "${out}/nextcloud.zip.tmp"
}

export_mailbox() { # <out> <slug> <login>
    local out="$1" slug="$2" login="$3"
    local tmp="/tmp/talos-cloud-mail-${slug}-$$"
    local nc=( "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -c nextcloud deployment/nextcloud -- )
    mkdir -p "${out}"
    "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
    if ! "${nc[@]}" runuser -u www-data -- sh -c '
            set -eu
            umask 077
            tmp="$1"; user="$2"
            mkdir -p "$tmp"
            config="$tmp/config.json"
            php /usr/share/talos-cloud/export/mail_config.php "$user" > "$config"
            python3 /usr/share/talos-cloud/export/mail_export.py "$tmp" < "$config"
            rm -f "$config"
        ' sh "${tmp}" "${login}"; then
        "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
        export_fail "the mailbox for ${login} could not be exported"
    fi
    if ! "${nc[@]}" tar -C "${tmp}" -cf - . 2>/dev/null | tar -C "${out}" -xf -; then
        "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
        export_fail "the mailbox could not be copied into the archive"
    fi
    "${nc[@]}" rm -rf "${tmp}" >/dev/null 2>&1 || true
}

export_storage_list() { # <endpoint>
    local page
    page="$(gateway_admin "$1" '{}' 2>/dev/null)" || return 1
    jq -e 'type == "array"' >/dev/null <<<"${page}" 2>/dev/null || return 1
    printf '%s' "${page}"
}

export_storage_cleanup() {
    local id="${EXPORT_STORAGE_KEY_ID:-}"
    if [ -n "${id}" ]; then
        if gateway_admin DeleteKey "$(jq -nc --arg id "${id}" '{id: $id}')" >/dev/null 2>&1; then
            if [ -n "${EXPORT_STORAGE_KEYS_DIR:-}" ]; then
                rm -f "${EXPORT_STORAGE_KEYS_DIR}/${id}"
            fi
        else
            echo "WARN: temporary storage key ${id} could not be removed" >&2
        fi
    fi
    if [ -n "${EXPORT_STORAGE_AWS_CONFIG:-}" ]; then
        rm -f "${EXPORT_STORAGE_AWS_CONFIG}"
    fi
    EXPORT_STORAGE_KEY_ID=""
    EXPORT_STORAGE_KEYS_DIR=""
    EXPORT_STORAGE_AWS_CONFIG=""
    return 0
}

export_storage() { # <out> <slug> <namespace> <keys_dir>
    local out="$1" slug="$2" namespace="$3" keys_dir="$4"
    mkdir -p "${out}" "${keys_dir}"
    local listing keys_json candidates
    local default_bucket="${namespace}-default" owner_key="${namespace}-default"
    local marker_name="owner-${namespace}"
    listing="$(export_storage_list ListBuckets)" ||
        export_fail "could not list the object store buckets"
    keys_json="$(export_storage_list ListKeysInfo)" ||
        export_fail "could not list the object store keys"

    candidates="$(jq -c --arg ns "${namespace}" '
        [ .[] | select(any(.globalAliases[]?; startswith($ns + "-")))
          | { id: .id,
              default: ((.globalAliases | index($ns + "-default")) != null),
              name: (.globalAliases | map(select(startswith($ns + "-"))) | sort | .[0]) } ]
    ' <<<"${listing}")" || export_fail "could not read the object store buckets"

    local default_info default_granted owner_candidates owner_id candidate
    jq -e 'any(.[]; .default == true)' >/dev/null <<<"${candidates}" 2>/dev/null ||
        export_fail "the account has no owned default storage bucket"
    default_info="$(gateway_admin GetBucketInfo "$(jq -nc --arg b "${default_bucket}" '{globalAlias: $b}')" 2>/dev/null)" ||
        export_fail "could not read the default storage bucket"
    jq -e '.keys | type == "array"' >/dev/null <<<"${default_info}" 2>/dev/null ||
        export_fail "the default storage bucket could not be read"
    default_granted="$(jq -r '.keys[]?.accessKeyId' <<<"${default_info}")" ||
        export_fail "the default storage bucket could not be read"
    owner_candidates="$(jq -r --arg n "${owner_key}" '.[] | select(.name == $n) | .accessKeyId' <<<"${keys_json}")" ||
        export_fail "could not read the object store keys"
    owner_id=""
    while IFS= read -r candidate; do
        [ -n "${candidate}" ] || continue
        if grep -qxF "${candidate}" <<<"${default_granted}"; then
            [ -z "${owner_id}" ] || export_fail "the account storage ownership is ambiguous"
            owner_id="${candidate}"
        fi
    done <<<"${owner_candidates}"
    [ -n "${owner_id}" ] || export_fail "the account has no owned default storage bucket"

    local marker_candidates marker_count marker_id
    marker_candidates="$(jq -r --arg n "${marker_name}" '.[] | select(.name == $n) | .accessKeyId' <<<"${keys_json}")" ||
        export_fail "could not read the object store keys"
    marker_count="$(grep -c . <<<"${marker_candidates}" || true)"
    if [ "${marker_count}" -gt 1 ]; then
        export_fail "the account storage ownership record is ambiguous"
    fi
    marker_id="$(printf '%s\n' "${marker_candidates}" | head -1)"

    local owned=() owned_bytes=0 bucket_name bucket_info bucket_keys bucket_bytes
    while IFS= read -r bucket_name; do
        [ -n "${bucket_name}" ] || continue
        bucket_info="$(gateway_admin GetBucketInfo "$(jq -nc --arg b "${bucket_name}" '{globalAlias: $b}')" 2>/dev/null)" ||
            export_fail "could not read the storage bucket ${bucket_name}"
        jq -e '.keys | type == "array"' >/dev/null <<<"${bucket_info}" 2>/dev/null ||
            export_fail "the storage bucket ${bucket_name} could not be read"
        bucket_keys="$(jq -r '.keys[]?.accessKeyId' <<<"${bucket_info}")" ||
            export_fail "the storage bucket ${bucket_name} could not be read"
        local owned_bucket=no
        if [ "${bucket_name}" = "${default_bucket}" ]; then
            if grep -qxF "${owner_id}" <<<"${bucket_keys}"; then owned_bucket=yes; fi
        elif [ -n "${marker_id}" ] && grep -qxF "${marker_id}" <<<"${bucket_keys}"; then
            owned_bucket=yes
        fi
        if [ "${owned_bucket}" = yes ]; then
            owned+=("${bucket_name}")
            bucket_bytes="$(jq -r '.bytes // 0' <<<"${bucket_info}")" || bucket_bytes=0
            [ -n "${bucket_bytes}" ] || bucket_bytes=0
            owned_bytes=$((owned_bytes + bucket_bytes))
        fi
    done < <(jq -r '.[].name' <<<"${candidates}")
    [ "${#owned[@]}" -gt 0 ] || export_fail "the account has no readable storage bucket"
    export_budget "$(dirname "${out}")" "${owned_bytes}"

    local key_name="talos-cloud-export-${slug}-$(date +%s)-${RANDOM}"
    local created key_id secret expiration
    EXPORT_STORAGE_KEYS_DIR="${keys_dir}"
    trap export_storage_cleanup EXIT
    expiration="$(jq -rn '((now + 3600) | todateiso8601)')" ||
        export_fail "could not compute the temporary key expiry"
    created="$(gateway_admin CreateKey "$(jq -nc --arg n "${key_name}" --arg e "${expiration}" \
        '{name: $n, expiration: $e}')" 2>/dev/null)" ||
        export_fail "could not create a temporary storage key"
    key_id="$(jq -r '.accessKeyId // empty' <<<"${created}")"
    secret="$(jq -r '.secretAccessKey // empty' <<<"${created}")"
    if [ -z "${key_id}" ] || [ -z "${secret}" ]; then
        export_fail "could not read the temporary storage key"
    fi
    EXPORT_STORAGE_KEY_ID="${key_id}"
    if ! printf '%s\n' "${key_id}" > "${keys_dir}/${key_id}"; then
        export_storage_cleanup
        export_fail "could not record the temporary storage key"
    fi

    local aws_config failed="" bucket aws_output aws_error
    aws_config="$(mktemp)"
    EXPORT_STORAGE_AWS_CONFIG="${aws_config}"
    printf '[default]\nregion = talos-cloud\ns3 =\n    addressing_style = path\n' > "${aws_config}"
    export AWS_CONFIG_FILE="${aws_config}"
    export AWS_ACCESS_KEY_ID="${key_id}"
    export AWS_SECRET_ACCESS_KEY="${secret}"
    export AWS_DEFAULT_REGION="talos-cloud"
    export AWS_EC2_METADATA_DISABLED="true"

    local bucket_id
    for bucket in "${owned[@]}"; do
        bucket_id="$(gateway_admin GetBucketInfo "$(jq -nc --arg b "${bucket}" '{globalAlias: $b}')" | jq -r '.id // empty')"
        if ! gateway_admin AllowBucketKey "$(jq -nc --arg b "${bucket_id}" --arg k "${key_id}" \
            '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: false}}')" >/dev/null 2>&1; then
            failed="could not grant read access to ${bucket}"
            break
        fi
        mkdir -p "${out}/${bucket}"
        if ! aws_output="$(aws --endpoint-url http://s3-gateway:9000 s3 sync "s3://${bucket}" "${out}/${bucket}" \
            --only-show-errors 2>&1)"; then
            aws_error="$(printf '%s' "${aws_output}" | tail -n 1 | head -c 120)"
            failed="could not export bucket ${bucket}: ${aws_error}"
            break
        fi
    done

    if ! gateway_admin DeleteKey "$(jq -nc --arg id "${key_id}" '{id: $id}')" >/dev/null 2>&1; then
        echo "WARN: temporary storage key ${key_id} could not be removed" >&2
        [ -n "${failed}" ] || failed="could not remove the temporary storage key"
    else
        rm -f "${keys_dir}/${key_id}"
        EXPORT_STORAGE_KEY_ID=""
    fi
    rm -f "${aws_config}"
    EXPORT_STORAGE_AWS_CONFIG=""
    unset AWS_CONFIG_FILE AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION AWS_EC2_METADATA_DISABLED
    trap - EXIT
    export_storage_cleanup
    [ -z "${failed}" ] || export_fail "${failed}"
}

build_account_export() { # <stage> <slug> <login> <subject> <archive> <keys_dir>
    local stage="$1" slug="$2" login="$3" subject="$4" archive="$5" keys_dir="$6"
    umask 077
    export_account_json "${stage}/account.json" "${login}" "${subject}"
    export_budget "${stage}" 0
    export_website_bundle "${stage}/website.bundle" "${login}"
    export_budget "${stage}" 0
    export_nextcloud_data "${stage}/nextcloud" "${login}"
    export_budget "${stage}" 0
    export_mailbox "${stage}/mail" "${slug}" "${login}"
    export_budget "${stage}" 0
    export_storage "${stage}/storage" "${slug}" "${subject}" "${keys_dir}"
    export_budget "${stage}" 0
    export_zip_room "${stage}"
    jq -n --arg account "${login}" --arg slug "${slug}" --argjson createdAt "$(date +%s)" '
        {
          format: 1,
          account: $account,
          slug: $slug,
          createdAt: $createdAt,
          contents: ["account.json", "website.bundle", "nextcloud", "mail", "storage"],
          exclusions: [
            {
              path: "nextcloud/tables",
              reason: "user_migration does not export tables; the DSAR operator procedure retrieves them as nextcloud-tables.zip",
              procedure: "docs/legal/dsar-procedure.md"
            },
            {
              path: "mail_account",
              reason: "mail settings are omitted from user_migration; the mailbox is exported over IMAP as mail/"
            }
          ]
        }' > "${stage}/manifest.json" || export_fail "could not write manifest.json"

    local part="${stage}/archive.zip"
    local destination="${archive}.part"
    local max="${EXPORT_MAX_BYTES:-1073741824}" size
    rm -f "${part}" "${destination}"
    if ! ( cd "${stage}" && zip -q -r -X "${part}" . ); then
        rm -f "${part}"
        export_fail "could not compress the export archive"
    fi
    size="$(stat -c %s "${part}" 2>/dev/null || echo 0)"
    if [ "${size}" -gt "${max}" ]; then
        rm -f "${part}"
        export_fail "the export exceeds the ${max}-byte size limit"
    fi
    if ! export_archive_lock "$(dirname "$(dirname "${archive}")")"; then
        rm -f "${part}"
        export_fail "could not take the shared export lock"
    fi
    export_archive_room "$(dirname "${archive}")" "${size}"
    if ! cp "${part}" "${destination}"; then
        exec 9>&-
        rm -f "${part}" "${destination}"
        export_fail "could not publish the export archive"
    fi
    exec 9>&-
    rm -f "${part}"
    mv "${destination}" "${archive}" || { rm -f "${destination}"; export_fail "could not publish the export archive"; }
}

export_active_request_id() { # <export_dir> <slug>
    local export_dir="$1" slug="$2" file candidate_id candidate_at winner_id="" winner_at=-1
    for file in "${export_dir}/requests/${slug}".*.json; do
        [ -e "${file}" ] || continue
        candidate_id="$(jq -r '.requestId // empty' "${file}" 2>/dev/null || true)"
        candidate_at="$(jq -r '.requestedAt // 0' "${file}" 2>/dev/null || true)"
        [[ "${candidate_id}" =~ ^[0-9a-f]{16,64}$ ]] || continue
        [[ "${candidate_at}" =~ ^[0-9]+$ ]] || candidate_at=0
        if [ "${candidate_at}" -gt "${winner_at}" ] ||
            { [ "${candidate_at}" -eq "${winner_at}" ] && [[ "${candidate_id}" > "${winner_id}" ]]; }; then
            winner_id="${candidate_id}"
            winner_at="${candidate_at}"
        fi
    done
    printf '%s' "${winner_id}"
}

export_process_request() { # <export_dir> <request_file>
    local export_dir="$1" request_file="$2"
    local slug login subject request_id derived
    slug="$(jq -r '.slug // empty' "${request_file}" 2>/dev/null || true)"
    login="$(jq -r '.login // empty' "${request_file}" 2>/dev/null || true)"
    subject="$(jq -r '.subject // empty' "${request_file}" 2>/dev/null || true)"
    request_id="$(jq -r '.requestId // empty' "${request_file}" 2>/dev/null || true)"

    if ! [[ "${request_id}" =~ ^[0-9a-f]{16,64}$ ]]; then
        return 0
    fi
    if ! export_valid_slug "${slug}"; then
        return 0
    fi
    local active_id
    active_id="$(export_active_request_id "${export_dir}" "${slug}")"
    if [ "${active_id}" != "${request_id}" ]; then
        return 0
    fi
    local result_file="${export_dir}/results/${request_id}.json"
    local archive="${export_dir}/archives/${slug}-${request_id}.zip"
    local log="${export_dir}/work/${slug}-${request_id}.log"
    if ! export_valid_login "${login}" || [ -z "${subject}" ]; then
        export_init_result "${request_file}" "${result_file}" failed 2>/dev/null || true
        export_write_result "${result_file}" failed "invalid export request" "" || true
        return 0
    fi
    derived="$(slugify_name "${login%@*}")"
    if [ "${derived}" != "${slug}" ]; then
        export_init_result "${request_file}" "${result_file}" failed 2>/dev/null || true
        export_write_result "${result_file}" failed "invalid export request" "" || true
        return 0
    fi

    local existing_status=""
    existing_status="$(jq -r '.status // empty' "${result_file}" 2>/dev/null || true)"
    if [ "${existing_status}" = "ready" ] && [ -f "${archive}" ]; then
        return 0
    fi
    if [ "${existing_status}" = "failed" ] || [ "${existing_status}" = "claimed" ]; then
        return 0
    fi
    export_init_result "${request_file}" "${result_file}" preparing ||
        { echo "WARN: could not mark export ${slug} preparing" >&2; return 0; }

    local stage
    stage="$(mktemp -d "/tmp/talos-cloud-export-${slug}.XXXXXX")" || {
        export_write_result "${result_file}" failed "could not prepare the export workspace" "" || true
        return 0
    }
    chmod 700 "${stage}" 2>/dev/null || true
    rm -f "${log}" "${archive}" "${archive}.part"

    if ! ( build_account_export "${stage}" "${slug}" "${login}" "${subject}" "${archive}" "${export_dir}/keys" ) >"${log}" 2>&1; then
        local reason
        reason="$(grep -m1 '^ERROR: ' "${log}" 2>/dev/null | sed 's/^ERROR: //' || true)"
        [ -n "${reason}" ] || reason="the export could not be built"
        reason="$(printf '%s' "${reason}" | head -c 200)"
        echo "WARN: export for ${slug} failed: ${reason}" >&2
        rm -rf "${stage}"
        rm -f "${archive}" "${archive}.part" "${log}"
        export_write_result "${result_file}" failed "${reason}" "" || true
        return 0
    fi

    local current_id current_active
    current_id="$(jq -r '.requestId // empty' "${request_file}" 2>/dev/null || true)"
    current_active="$(export_active_request_id "${export_dir}" "${slug}")"
    if [ ! -f "${request_file}" ] || [ "${current_id}" != "${request_id}" ] ||
        [ "${current_active}" != "${request_id}" ]; then
        echo "WARN: export for ${slug} belongs to a replaced account; discarding" >&2
        rm -rf "${stage}"
        rm -f "${archive}" "${archive}.part" "${result_file}" "${log}"
        return 0
    fi

    rm -rf "${stage}"
    rm -f "${log}"
    local size now_ms
    size="$(stat -c %s "${archive}" 2>/dev/null || echo 0)"
    now_ms="$(( $(date +%s) * 1000 ))"
    export_write_result "${result_file}" ready "" "${now_ms}" || true
    echo "    exported ${slug} (${size} bytes)"
}

process_account_exports() {
    local export_dir="${EXPORT_DIR:-}"
    [ -n "${export_dir}" ] || return 0
    mkdir -p "${export_dir}/requests" "${export_dir}/archives" "${export_dir}/work" \
        "${export_dir}/results" "${export_dir}/keys" ||
        export_fail "could not prepare the export directory ${export_dir}"
    export_cleanup "${export_dir}"
    export_cleanup_storage_keys "${export_dir}"
    export_cleanup_nextcloud_tmp
    local request_file
    for request_file in "${export_dir}/requests"/*.json; do
        [ -e "${request_file}" ] || continue
        export_process_request "${export_dir}" "${request_file}"
    done
}
