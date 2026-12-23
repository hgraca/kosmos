#!/usr/bin/env bash
# Sourced, never executed: the drive's fence — the one operation that makes the
# drive's data safe to copy or replace, and the one inverse that puts back
# exactly what it changed.
#
# Three writers reach that data, and each needs its own fence:
#
#   web       maintenance mode: the app answers 503 and accepts no writes
#   worker    the cron sidecar's crontab, and the job already running: taking
#             the crontab stops new runs, `pkill` stops the one in flight
#   database  ALLOW_CONNECTIONS false: a `DROP DATABASE` needs every session
#             gone, and a retrying client opens a new one
#
# Maintenance mode alone is not a fence: it is a web fence, and the worker writes
# without going through the web side. Neither the web fence nor `scale --replicas
# =0` is enough on its own — stopping the pod costs an outage and, on a cluster
# that runs a locally-built image, risks the node evicting that image before the
# pod comes back. So the drive is fenced in place.
#
#   drive_fence_up [--database] [--allow-stop] [web|worker|database …]
#   drive_fence_down <fatal|best-effort> [web|worker|database …]
#
# The first `drive_fence_up` records what it found, once, and the inverse
# consults that record: a fence found up stays up, a crontab found absent stays
# absent, a database that did not exist is not "reopened", and a database found
# closed is refused rather than taken over — the operator reopens it. A later call applies a
# tier again without overwriting the record — a restore restarts the drive's pod,
# and the fresh pod brings a fresh crontab that has to be fenced a second time.
#
# `drive_fence_down` finishes by reporting every fence this run still holds,
# including the tiers it was not asked to put back: a worker left fenced, a drive
# left in maintenance mode or a database left closed is a failure the run
# reports, not a state the operator discovers.
#
# Needs: KUBECTL (array), TALOS_CLOUD_NAMESPACE and `fail` in the caller.

DRIVE_DEPLOYMENT=deployment/nextcloud
DRIVE_APP_CONTAINER=nextcloud
DRIVE_CRON_CONTAINER=nextcloud-cron
DRIVE_POD_LABEL=app.kubernetes.io/name=nextcloud
DRIVE_CRON_FILE=/var/spool/cron/crontabs/www-data
DRIVE_DATABASE=nextcloud

# Recorded once, on the first fence_up: what was there, so the inverse knows
# what is this run's to put back.
DRIVE_FENCE_RECORDED=no
DRIVE_FENCE_WEB_FOUND=unknown   # enabled | disabled | absent | unknown
DRIVE_FENCE_WEB_ACTION=none     # none | fenced | stopped | unknown
DRIVE_FENCE_WORKER_FOUND=unknown  # taken | absent | none | unknown
DRIVE_FENCE_WORKER_TAKEN=no
DRIVE_FENCE_WORKER_REPLACED=no
DRIVE_FENCE_JOB_RUNNING=no
DRIVE_FENCE_DB_CLOSED=no
_drive_cron_saved=""
_drive_allow_stop=no

# The pod a fence operation captured: every exec of that operation targets it, so
# kubernetes cannot pick a different pod between the calls of one fence.
_drive_exec_target() {
    printf '%s' "${_drive_target:-${DRIVE_DEPLOYMENT}}"
}

_drive_occ() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
        -c "${DRIVE_APP_CONTAINER}" -- \
        runuser -u www-data -- php /var/www/html/occ "$@"
}

# present | absent | unknown — a read that fails is not "not deployed", or a
# transient API error would turn a required fence into a successful no-op.
_drive_deployment_state() {
    local err
    if err="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get "${DRIVE_DEPLOYMENT}" 2>&1 >/dev/null)"; then
        printf 'present'
        return 0
    fi
    case "${err}" in
    *"not found"* | *NotFound*) printf 'absent' ;;
    *) printf 'unknown' ;;
    esac
}

# Prints the pod's name, empty when the deployment runs none. The exit status is
# the read's own: callers must not read a failed read as "no pod".
_drive_pod() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pod -l "${DRIVE_POD_LABEL}" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null
}

# enabled | disabled | unknown — an unreadable answer is never read as "off":
# clearing a fence that is up would undo somebody else's decision.
_drive_maintenance_state() {
    local answer
    answer="$(_drive_occ maintenance:mode 2>/dev/null)" || {
        printf 'unknown'
        return 0
    }
    case "${answer}" in
    *"currently enabled"*) printf 'enabled' ;;
    *"currently disabled"*) printf 'disabled' ;;
    *) printf 'unknown' ;;
    esac
}

# The web state is the one the inverse cannot infer from what it did, so it is
# recorded, once; the worker and the database record it by what they took.
_drive_record_web() {
    if [ "${DRIVE_FENCE_RECORDED}" = no ]; then DRIVE_FENCE_WEB_FOUND="$1"; fi
}

# The fence is only worth anything if it is read back: a drive that answers 503
# is a fenced drive, a drive that answers anything else is not.
_drive_expect_maintenance() {
    local got
    got="$(_drive_maintenance_state)"
    if [ "${got}" != "$1" ]; then
        fail "the drive reports maintenance '${got}', expected '$1'"
    fi
}

# The only fence that stops a drive that will not answer: a pod that is starting
# or crash-looping still holds the volume and the database.
_drive_stop_drive() { # <why>
    local pod
    printf '    %s\n' "$1" >&2
    # Before the request: a scaling that applied but whose answer was lost must
    # still be this run's to start again.
    DRIVE_FENCE_WEB_ACTION=stopped
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" scale "${DRIVE_DEPLOYMENT}" --replicas=0 >/dev/null ||
        fail "the drive can neither be fenced nor stopped"
    if ! pod="$(_drive_pod)"; then
        fail "could not ask for the drive's pod after stopping it"
    fi
    if [ -n "${pod}" ]; then
        "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=delete "pod/${pod}" \
            --timeout=180s >/dev/null ||
            fail "the drive's pod did not stop; it would keep writing"
    fi
}

_drive_web_up() {
    local pod state
    case "$(_drive_deployment_state)" in
    absent)
        _drive_record_web absent
        printf '    the drive is not deployed: no web fence to take\n'
        return 0
        ;;
    unknown)
        fail "could not ask whether the drive is deployed; refusing to fence blind"
        ;;
    esac
    if ! pod="$(_drive_pod)"; then
        fail "could not ask for the drive's pod; refusing to fence blind"
    fi
    _drive_target="pod/${pod}"
    if [ -z "${pod}" ]; then
        _drive_record_web absent
        if [ "${_drive_require_pod}" = yes ]; then
            # A deployment with no pod is not fenced: it can start one at any
            # moment, and a copy taken then is a copy of a drive that may write.
            fail "the drive has no pod to fence; a copy now would not be quiesced"
        fi
        if [ "${_drive_allow_stop}" = yes ]; then
            # The caller restarts it, on the archive's fenced config: the inverse
            # starts it and clears that fence.
            _drive_stop_drive "the drive has no pod; this run starts it again"
            return 0
        fi
        printf '    the drive has no pod: nothing to quiesce\n'
        return 0
    fi
    state="$(_drive_maintenance_state)"
    _drive_record_web "${state}"
    case "${state}" in
    enabled)
        printf '    the drive is already in maintenance mode; it stays there\n'
        ;;
    disabled)
        # Recorded before the request: a fence that applied but whose answer was
        # lost is still this run's to lift.
        DRIVE_FENCE_WEB_ACTION=fenced
        if ! _drive_occ maintenance:mode --on >/dev/null 2>&1; then
            if [ "${_drive_allow_stop}" = yes ]; then
                DRIVE_FENCE_WEB_ACTION=none
                _drive_stop_drive "the drive cannot be fenced; stopping it for the copy"
                return 0
            fi
            fail "could not put the drive into maintenance mode"
        fi
        _drive_expect_maintenance enabled
        printf '    the drive is in maintenance mode\n'
        ;;
    *)
        if [ "${_drive_allow_stop}" = yes ]; then
            _drive_stop_drive "the drive cannot be fenced; stopping it for the copy"
            return 0
        fi
        fail "could not read the drive's maintenance state"
        ;;
    esac
}

# running | idle | unknown — pgrep's own "no match" and a failed exec look the
# same from outside, so the container answers the question and kubectl's exit
# status is the only failure signal.
_drive_job_state() {
    local answer
    if ! answer="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
        -c "${DRIVE_CRON_CONTAINER}" -- \
        sh -c 'pgrep -f [c]ron\.php >/dev/null 2>&1; case $? in 0) echo running ;; 1) echo idle ;; *) echo unknown ;; esac' 2>/dev/null)"; then
        printf 'unknown'
        return 0
    fi
    case "${answer}" in
    running | idle) printf '%s' "${answer}" ;;
    *) printf 'unknown' ;;
    esac
}

_drive_worker_up() {
    local err pod waited=0 taken=no why tries
    # Already fenced on this pod: its crontab file is gone, so re-reading it would
    # destroy the only copy there is to put back.
    if [ "${DRIVE_FENCE_WORKER_TAKEN}" = yes ] && [ -e "${_drive_cron_saved}" ]; then
        printf '    the drive cron worker is already fenced\n'
        return 0
    fi
    if ! pod="$(_drive_pod)"; then
        fail "could not ask for the drive's pod; refusing to fence blind"
    fi
    if [ -z "${pod}" ]; then
        if [ "${_drive_require_pod}" = yes ]; then
            fail "the drive has no pod to fence; a copy now would not be quiesced"
        fi
        printf '    the drive has no pod: no worker to fence\n'
        return 0
    fi
    _drive_target="pod/${pod}"
    if [ -n "${_drive_cron_saved}" ]; then
        rm -f "${_drive_cron_saved}"
        _drive_cron_saved=""
    fi
    # Any other exec error — a sidecar still starting among them — is not "no
    # worker": it fails, rather than leaving an unfenced schedule behind.
    err="$(mktemp)"
    _drive_cron_saved="$(mktemp)"
    if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
        -c "${DRIVE_CRON_CONTAINER}" -- cat "${DRIVE_CRON_FILE}" \
        >"${_drive_cron_saved}" 2>"${err}"; then
        taken=yes
        if [ "${DRIVE_FENCE_RECORDED}" = no ]; then DRIVE_FENCE_WORKER_FOUND=taken; fi
        # Recorded before the request, so a removal whose answer was lost is
        # still this run's to put back.
        DRIVE_FENCE_WORKER_TAKEN=yes
        "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
            -c "${DRIVE_CRON_CONTAINER}" -- rm -f "${DRIVE_CRON_FILE}" >/dev/null 2>&1 ||
            fail "could not take the drive's crontab away; its worker would keep writing"
    elif grep -qi "is not valid for pod\|container not found" "${err}"; then
        rm -f "${_drive_cron_saved}" "${err}"
        _drive_cron_saved=""
        printf '    the drive runs no cron worker\n'
        return 0
    elif grep -qi -- "${DRIVE_CRON_FILE}: no such file" "${err}"; then
        if [ "${DRIVE_FENCE_RECORDED}" = no ]; then DRIVE_FENCE_WORKER_FOUND=absent; fi
        # A pod that has just started has not written its schedule yet. Only a
        # schedule that stays absent is an absent worker — unless the first
        # fence already found none, in which case there is nothing to wait for.
        if [ "${DRIVE_FENCE_RECORDED}" = yes ] &&
            { [ "${DRIVE_FENCE_WORKER_FOUND}" != absent ] || [ "${DRIVE_FENCE_WORKER_REPLACED}" = yes ]; }; then
            tries=0
            while [ "${tries}" -lt 20 ]; do
                sleep 2
                tries=$((tries + 2))
                if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
                    -c "${DRIVE_CRON_CONTAINER}" -- cat "${DRIVE_CRON_FILE}" \
                    >"${_drive_cron_saved}" 2>"${err}"; then
                    taken=yes
                    DRIVE_FENCE_WORKER_TAKEN=yes
                    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
                        -c "${DRIVE_CRON_CONTAINER}" -- rm -f "${DRIVE_CRON_FILE}" >/dev/null 2>&1 ||
                        fail "could not take the drive's crontab away; its worker would keep writing"
                    break
                fi
                grep -qi -- "${DRIVE_CRON_FILE}: no such file" "${err}" || break
            done
        fi
        if [ "${taken}" = no ]; then
            # No schedule is no worker, but a job may already be running from one
            # that existed before: the wait below still has to prove it is not.
            rm -f "${_drive_cron_saved}"
            _drive_cron_saved=""
        fi
    else
        why="$(head -1 "${err}" 2>/dev/null)"
        rm -f "${_drive_cron_saved}" "${err}"
        _drive_cron_saved=""
        fail "could not read the drive's crontab: ${why}"
    fi
    # Taking the file away only stops future launches; a job already running is
    # not stopped by that, and it is the one that writes mid-copy. It is a fence
    # of its own: there is no crontab to put back, only a writer to wait out.
    DRIVE_FENCE_JOB_RUNNING=yes
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
        -c "${DRIVE_CRON_CONTAINER}" -- pkill -f cron.php >/dev/null 2>&1 || true
    while [ "${waited}" -lt 60 ]; do
        case "$(_drive_job_state)" in
        idle) break ;;
        running)
            sleep 1
            waited=$((waited + 1))
            ;;
        *)
            rm -f "${err}"
            fail "could not ask whether a background job is running; it may be writing"
            ;;
        esac
    done
    rm -f "${err}"
    if [ "${waited}" -ge 60 ]; then
        fail "a background job is still running; it would keep writing during the copy"
    fi
    DRIVE_FENCE_JOB_RUNNING=no
    if [ "${taken}" = yes ]; then
        printf '    the drive cron worker is fenced\n'
    else
        printf '    the drive has no cron schedule, and no job running\n'
    fi
}

_drive_worker_down() {
    local mode="$1"
    if [ "${DRIVE_FENCE_JOB_RUNNING}" = yes ]; then
        # Putting the schedule back would launch more jobs beside the one still
        # running: the crontab stays fenced, and the report names it.
        printf 'WARN: a background job may still be running; the crontab stays fenced\n' >&2
        return 0
    fi
    if [ "${DRIVE_FENCE_WORKER_TAKEN}" = no ]; then return 0; fi
    if [ "${DRIVE_FENCE_WORKER_FOUND}" = absent ]; then
        # It had no schedule before this run, so the fresh pod's is removed
        # rather than written back: a worker somebody turned off stays off.
        if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
            -c "${DRIVE_CRON_CONTAINER}" -- rm -f "${DRIVE_CRON_FILE}" >/dev/null 2>&1; then
            DRIVE_FENCE_WORKER_FOUND=unknown  # taken | absent | none | unknown
DRIVE_FENCE_WORKER_TAKEN=no
            rm -f "${_drive_cron_saved}"
            _drive_cron_saved=""
            printf '    the drive cron worker stays off, as it was found\n'
            return 0
        fi
        if [ "${mode}" = fatal ]; then
            fail "could not take the drive's crontab away; its worker is on again"
        fi
        printf 'WARN: could not take the drive crontab away; its worker may be on\n' >&2
        return 0
    fi
    if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec -i "$(_drive_exec_target)" \
        -c "${DRIVE_CRON_CONTAINER}" -- sh -c "cat > ${DRIVE_CRON_FILE}" \
        <"${_drive_cron_saved}" >/dev/null 2>&1; then
        DRIVE_FENCE_WORKER_FOUND=unknown  # taken | absent | none | unknown
DRIVE_FENCE_WORKER_TAKEN=no
        rm -f "${_drive_cron_saved}"
        _drive_cron_saved=""
        printf '    the drive cron worker is running again\n'
        return 0
    fi
    if [ "${mode}" = fatal ]; then
        fail "could not put the drive's crontab back; its background jobs are off"
    fi
    printf 'WARN: could not put the drive crontab back; its background jobs are off\n' >&2
}

_drive_pg_sql() { # <sql> — ON_ERROR_STOP, because psql -c exits 0 after an SQL error
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec statefulset/postgresql -- \
        psql -U postgres -d postgres -v ON_ERROR_STOP=1 -tAc "$1" >/dev/null
}

# open | closed | absent | unknown — never "absent" from a read that failed, and
# a database somebody else already closed is not this run's to reopen.
_drive_database_state() {
    local answer
    if ! answer="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" exec statefulset/postgresql -- \
        psql -U postgres -d postgres -v ON_ERROR_STOP=1 -tAc \
        "select datallowconn from pg_database where datname = '${DRIVE_DATABASE}'" 2>/dev/null)"; then
        printf 'unknown'
        return 0
    fi
    case "$(printf '%s' "${answer}" | tr -d '[:space:]')" in
    t) printf 'open' ;;
    f) printf 'closed' ;;
    "") printf 'absent' ;;
    *) printf 'unknown' ;;
    esac
}

# Read before any tier is mutated: a restore that is going to be refused must not
# have fenced the drive first.
drive_fence_check_database() {
    case "$(_drive_database_state)" in
    absent | open) return 0 ;;
    closed) fail "the drive database is already closed to connections: reopen it before restoring" ;;
    *) fail "could not ask whether the drive's database accepts connections; refusing to fence blind" ;;
    esac
}

_drive_database_up() {
    local state
    state="$(_drive_database_state)"
    case "${state}" in
    absent)
        printf '    the drive has no database to fence\n'
        ;;
    open)
        # Recorded before the request: a close that applied but whose answer was
        # lost is still this run's to reopen, and the inverse rechecks the state.
        DRIVE_FENCE_DB_CLOSED=yes
        _drive_pg_sql "ALTER DATABASE ${DRIVE_DATABASE} WITH ALLOW_CONNECTIONS false" ||
            fail "could not close the drive's database to new connections"
        # Ending the sessions is not enough: the drive's cron sidecar reconnects
        # on its own, which is why the database is closed to new ones as well.
        _drive_pg_sql "select pg_terminate_backend(pid) from pg_stat_activity where datname = '${DRIVE_DATABASE}'" ||
            fail "could not end the drive's database sessions; DROP DATABASE would block"
        printf "    the drive's database is closed to new connections\n"
        ;;
    closed)
        # Not this run's fence to take over, and not one to leave half-applied
        # either: a restore replaces the database, so it needs it open, and the
        # operator is the one who decides to open a fence they put up.
        fail "the drive database is already closed to connections: reopen it before restoring"
        ;;
    *)
        fail "could not ask whether the drive has a database; refusing to fence blind"
        ;;
    esac
}

_drive_database_down() {
    local mode="$1" state
    if [ "${DRIVE_FENCE_DB_CLOSED}" = no ]; then return 0; fi
    state="$(_drive_database_state)"
    if [ "${state}" = open ]; then
        DRIVE_FENCE_DB_CLOSED=no
        printf "    the drive's database accepts connections again\n"
        return 0
    fi
    if [ "${state}" = closed ] &&
        _drive_pg_sql "ALTER DATABASE ${DRIVE_DATABASE} WITH ALLOW_CONNECTIONS true"; then
        DRIVE_FENCE_DB_CLOSED=no
        printf "    the drive's database accepts connections again\n"
        return 0
    fi
    if [ "${mode}" = fatal ]; then
        fail "the drive's database '${DRIVE_DATABASE}' is ${state} and not accepting connections"
    fi
    printf "WARN: the drive database was left closed, or is gone\n" >&2
}

# The tiers of a fence this run still holds, space-separated: empty when it holds
# none. A failure path that cannot clear everything keeps its writers stopped,
# and asks this rather than guessing.
drive_fence_held() {
    local left=""
    if [ "${DRIVE_FENCE_WEB_ACTION}" = fenced ] || [ "${DRIVE_FENCE_WEB_ACTION}" = stopped ]; then
        left="${left} web"
    fi
    if [ "${DRIVE_FENCE_WEB_ACTION}" = unknown ]; then left="${left} web"; fi
    if [ "${DRIVE_FENCE_WORKER_TAKEN}" = yes ]; then left="${left} worker"; fi
    if [ "${DRIVE_FENCE_DB_CLOSED}" = yes ]; then left="${left} database"; fi
    if [ "${DRIVE_FENCE_JOB_RUNNING}" = yes ]; then left="${left} job"; fi
    printf '%s' "${left# }"
}

_drive_report_remaining() {
    local mode="$1" tier left
    left="$(drive_fence_held)"
    for tier in ${left}; do
        case "${tier}" in
        web)
            case "${DRIVE_FENCE_WEB_ACTION}" in
            fenced) printf 'WARN: the drive is still in maintenance mode from this run\n' >&2 ;;
            stopped) printf 'WARN: the drive is still stopped by this run\n' >&2 ;;
            *) printf 'WARN: the drive maintenance state is still unreadable\n' >&2 ;;
            esac
            ;;
        worker) printf 'WARN: the drive crontab is still fenced by this run\n' >&2 ;;
        database) printf "WARN: the drive's database is still closed to connections by this run\n" >&2 ;;
        job) printf 'WARN: a background job in the drive may still be running\n' >&2 ;;
        esac
    done
    if [ -n "${left}" ] && [ "${mode}" = fatal ]; then
        fail "this run left a fence up; the WARN lines above are what to clear by hand"
    fi
}

_drive_web_down() {
    local mode="$1"
    case "${DRIVE_FENCE_WEB_ACTION}" in
    fenced)
        if _drive_occ maintenance:mode --off >/dev/null 2>&1; then
            DRIVE_FENCE_WEB_ACTION=none
            printf '    the drive answers again\n'
            return 0
        fi
        if [ "${mode}" = fatal ]; then
            fail "the drive did not leave maintenance mode"
        fi
        printf 'WARN: the drive did not leave maintenance mode\n' >&2
        ;;
    stopped)
        # The drive comes back the way it was found: running, and answering. The
        # fresh pod reads the restored config.php, which is fenced.
        if ! "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" scale "${DRIVE_DEPLOYMENT}" --replicas=1 >/dev/null 2>&1; then
            if [ "${mode}" = fatal ]; then
                fail "could not start the drive again"
            fi
            printf 'WARN: the drive is still stopped\n' >&2
            return 0
        fi
        if [ "${DRIVE_FENCE_WEB_FOUND}" = unknown ]; then
            # The state was never readable before the run: it is not this run's
            # to clear, and with the pod back up it can at least be read now.
            case "$(_drive_maintenance_state)" in
            disabled)
                DRIVE_FENCE_WEB_ACTION=none
                printf '    the drive is started again, answering\n'
                ;;
            enabled)
                # Not this run's fence, and it was never readable before: left
                # as it is, and reported.
                DRIVE_FENCE_WEB_ACTION=unknown
                printf 'WARN: the drive is started, and in maintenance mode it was found in\n' >&2
                ;;
            *)
                DRIVE_FENCE_WEB_ACTION=unknown
                printf 'WARN: the drive is started, and its maintenance state is still unreadable\n' >&2
                ;;
            esac
            return 0
        fi
        if _drive_occ maintenance:mode --off >/dev/null 2>&1; then
            DRIVE_FENCE_WEB_ACTION=none
            printf '    the drive is started again, answering\n'
            return 0
        fi
        DRIVE_FENCE_WEB_ACTION=fenced
        if [ "${mode}" = fatal ]; then
            fail "the drive is started but still in maintenance mode"
        fi
        printf 'WARN: the drive is started but still in maintenance mode\n' >&2
        ;;
    *)
        # A fence found up is not this run's to lift, and it is reported: a drive
        # that answers 503 for a reason nobody recorded is exactly what the
        # operator must hear about.
        if [ "${DRIVE_FENCE_WEB_FOUND}" = enabled ]; then
            printf 'WARN: the drive was already in maintenance mode before this run; it stays\n' >&2
        fi
        ;;
    esac
}

# --database adds the tier a copy never needs and a replace always does;
# --allow-stop lets a drive that will not answer be stopped instead.
drive_fence_up() {
    local tiers="" tier with_database=no
    _drive_allow_stop=no
    _drive_require_pod=no
    for tier in "$@"; do
        case "${tier}" in
        --database) with_database=yes ;;
        --allow-stop) _drive_allow_stop=yes ;;
        --require-pod) _drive_require_pod=yes ;;
        web | worker | database) tiers="${tiers} ${tier}" ;;
        *) fail "drive_fence_up: unknown argument '${tier}'" ;;
        esac
    done
    if [ -z "${tiers}" ]; then
        tiers="web worker"
    fi
    if [ "${with_database}" = yes ] && ! grep -qw database <<<"${tiers}"; then
        tiers="${tiers} database"
    fi
    if grep -qw database <<<"${tiers}"; then drive_fence_check_database; fi
    for tier in ${tiers}; do
        case "${tier}" in
        web) _drive_web_up ;;
        worker) _drive_worker_up ;;
        database) _drive_database_up ;;
        esac
    done
    DRIVE_FENCE_RECORDED=yes
}

# The drive's pod is gone: its crontab went with it and the next start writes a
# fresh one, so the worker is no longer this run's to put back.
drive_fence_forget_worker() {
    if [ -n "${_drive_cron_saved}" ]; then rm -f "${_drive_cron_saved}"; fi
    _drive_cron_saved=""
    # What was found survives the pod: a schedule somebody turned off stays off.
    # The replacement is new though, and its own schedule may not exist yet.
    DRIVE_FENCE_WORKER_TAKEN=no
    DRIVE_FENCE_WORKER_REPLACED=yes
    _drive_target=""
}

# A web state found and not taken is not this run's to lift, but a restore
# replaces config.php with the archive's — so the found fence is put back after
# the replacement, before the final teardown.
drive_fence_reconcile_web() {
    if [ "${DRIVE_FENCE_WEB_FOUND}" != enabled ] || [ "${DRIVE_FENCE_WEB_ACTION}" != none ]; then
        return 0
    fi
    if _drive_occ maintenance:mode --on >/dev/null 2>&1; then
        printf '    the maintenance fence found before this run is put back\n'
        return 0
    fi
    fail "could not put back the maintenance fence this run found"
}

# The extraction replaces config.php, which is where the web fence lives: it is
# taken again on the running pod, before anything reopened.
drive_fence_reapply_web() {
    if [ "${DRIVE_FENCE_WEB_ACTION}" != fenced ] && [ "${DRIVE_FENCE_WEB_FOUND}" != enabled ]; then
        return 0
    fi
    _drive_occ maintenance:mode --on >/dev/null 2>&1 ||
        fail "could not fence the drive again after the extraction"
    _drive_expect_maintenance enabled
    printf '    the drive is fenced again after the extraction\n'
}

# The report alone, for a failure path that keeps its fences on purpose.
drive_fence_report() {
    _drive_report_remaining "${1:-best-effort}"
}

drive_fence_down() {
    local mode="${1:-fatal}" tiers="" tier partial=no
    shift || true
    case "${mode}" in
    fatal | best-effort) ;;
    *) fail "drive_fence_down: mode must be fatal or best-effort, not '${mode}'" ;;
    esac
    for tier in "$@"; do
        case "${tier}" in
        --partial) partial=yes ;;
        web | worker | database) tiers="${tiers} ${tier}" ;;
        *) fail "drive_fence_down: unknown argument '${tier}'" ;;
        esac
    done
    # The database first: the web and worker fences must stay up if it cannot be
    # reopened, or the drive serves against a closed one.
    [ -n "${tiers}" ] || tiers="database worker web"
    for tier in ${tiers}; do
        case "${tier}" in
        web) _drive_web_down "${mode}" ;;
        worker) _drive_worker_down "${mode}" ;;
        database)
            _drive_database_down "${mode}"
            # A database that is still closed keeps the web and worker fences up:
            # a drive serving beside it writes into an error.
            if [ "${DRIVE_FENCE_DB_CLOSED}" = yes ]; then
                break
            fi
            ;;
        esac
    done
    # --partial is for a caller that releases one tier in the middle of its work
    # and reports the rest itself, as a restore does before it restarts the drive.
    if [ "${partial}" = no ]; then _drive_report_remaining "${mode}"; fi
}
