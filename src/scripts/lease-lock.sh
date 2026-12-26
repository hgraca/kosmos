#!/usr/bin/env bash
# Sourced, never executed: one Kubernetes Lease serialises the runs of a job
# that rewrites state nothing else can see.
#
# A lock file cannot do it: the same job runs from a workstation `make` target
# and from a CronJob in the cluster, on no shared volume. The Lease is the one
# object both reach, and it expires, so a run that dies does not wedge the next
# one forever.
#
# The caller sets LEASE_NAME and LEASE_LABEL, chooses LEASE_SECONDS and
# LEASE_WAIT_SECONDS, provides KUBECTL (an array) and TALOS_CLOUD_NAMESPACE, then:
#
#   . src/scripts/lease-lock.sh
#   lease_lock_init
#   trap '<cleanup: lease_lock_cleanup>' EXIT
#   if ! lease_lock_acquire; then ...; fi
#
# lease_lock_acquire returns 0 when this run holds the lease and 1 when the
# wait ran out; either way it names the holder it found. A run that loses the
# lease while working is stopped: continuing beside the new holder is the
# corruption the lease exists to prevent.
#
# Every write is guarded by the object's `metadata.resourceVersion`, not by the
# timestamps: a `test` op on a MicroTime field compares the raw JSON, whose
# representation is not stable, so the patch was rejected instead of applied.

LEASE_NAME="${LEASE_NAME:-}"
LEASE_LABEL="${LEASE_LABEL:-run}"
LEASE_SECONDS="${LEASE_SECONDS:-900}"
LEASE_WAIT_SECONDS="${LEASE_WAIT_SECONDS:-600}"
LEASE_HOLDER="${HOSTNAME:-host}-$$-$(date +%s)-${RANDOM}"
LEASE_RENEW_SECONDS=60
# An annotation on the lease is the durable record of a fence a run could not
# clear: the lock expires, and the next run must refuse until it is gone.
LEASE_FENCE_ANNOTATION="talos-cloud.local/uncleared-fence"
LEASE_EXPIRY_MARGIN=5
LEASE_RENEWED_RV=""
LEASE_RENEWED_RV_FILE=""
LEASE_RENEW_PID=""
# shellcheck disable=SC2034  # read by the caller's cleanup
LEASE_LOST=no

lease_lock_init() {
    if [ -z "${LEASE_NAME}" ]; then
        printf 'FATAL: lease_lock_init needs LEASE_NAME\n' >&2
        exit 1
    fi
    # A duration shorter than the renewal margin would expire before the first
    # renewal, so it is floored; the interval is a third of it, capped at 60s.
    if [ "${LEASE_SECONDS}" -lt 30 ]; then
        printf 'WARN: LEASE_SECONDS=%s is below the 30s floor; using 30\n' "${LEASE_SECONDS}" >&2
        LEASE_SECONDS=30
    fi
    LEASE_RENEW_SECONDS=$((LEASE_SECONDS / 3))
    [ "${LEASE_RENEW_SECONDS}" -le 60 ] || LEASE_RENEW_SECONDS=60
# An annotation on the lease is the durable record of a fence a run could not
# clear: the lock expires, and the next run must refuse until it is gone.
LEASE_FENCE_ANNOTATION="talos-cloud.local/uncleared-fence"
    # The renewal loop runs in a subshell and cannot set a variable in this one:
    # it signals, and this trap is how the run learns it lost the lease. The run
    # then stops, and its cleanup reads LEASE_LOST to leave the fences alone.
    LEASE_RENEWED_RV_FILE="$(mktemp)"
    trap 'LEASE_LOST=yes; exit 1' TERM
}

# The lease's identity; a failed read is not "no holder", so callers fail closed.
lease_lock_exists() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        -o name --ignore-not-found 2>/dev/null
}

lease_lock_holder() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        -o jsonpath='{.spec.holderIdentity}' 2>/dev/null
}

# "<holder>|<resourceVersion>" in one read, so the two cannot come from
# different states of the object.
lease_lock_state() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        -o jsonpath='{.spec.holderIdentity}{"|"}{.metadata.resourceVersion}' 2>/dev/null
}

# True only when the API confirmed the lease does not exist: a failed read is
# not an absent lease.
lease_lock_absent() {
    local name
    name="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        --ignore-not-found -o name 2>/dev/null)" || return 1
    [ -z "${name}" ]
}

# "<renewTime>|<leaseDurationSeconds>|<resourceVersion>" in one read: the expiry
# decision and the version it is guarded by must describe the same object, or a
# renewal between the two reads is read as an expired lease and taken over.
lease_lock_snapshot() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        -o jsonpath='{.spec.renewTime}{"|"}{.spec.leaseDurationSeconds}{"|"}{.metadata.resourceVersion}' 2>/dev/null
}

# RFC3339 to epoch seconds; fails rather than calling a broken value stale.
lease_lock_epoch() {
    local value="${1%%.*}" epoch
    epoch="$(printf '%s' "${value%Z}Z" | jq -R 'fromdateiso8601' 2>/dev/null)" || return 1
    [ -n "${epoch}" ] || return 1
    printf '%s\n' "${epoch}"
}

# Seconds left on the holder's lease; fails when that cannot be told.
lease_lock_remaining() {
    local renew duration epoch left
    renew="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        -o jsonpath='{.spec.renewTime}' 2>/dev/null)" || return 1
    duration="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        -o jsonpath='{.spec.leaseDurationSeconds}' 2>/dev/null)" || return 1
    [ -n "${renew}" ] && [ -n "${duration}" ] || return 1
    epoch="$(lease_lock_epoch "${renew}")" || return 1
    left=$((epoch + duration - $(date +%s)))
    if [ "${left}" -gt 0 ]; then echo "${left}"; else echo 0; fi
}

lease_lock_take() {
    local exists version renew renewal payload state snapshot duration epoch
    # Fail closed: a lease that cannot be read is not a free one, and a run that
    # took it on that guess would be the second run the lock exists to prevent.
    if ! exists="$(lease_lock_exists)"; then
        return 1
    fi
    # Lease timestamps are MicroTime: the API rejects one without a fraction;
    # the lock compares whole seconds.
    renewal="$(date -u +%Y-%m-%dT%H:%M:%S.000000Z)"
    if [ -z "${exists}" ]; then
        # A create that loses the race fails with AlreadyExists and changes
        # nothing, so the caller simply retries.
        cat <<EOF | "${KUBECTL[@]}" create -f - >/dev/null 2>&1 || true
apiVersion: coordination.k8s.io/v1
kind: Lease
metadata:
  name: ${LEASE_NAME}
  namespace: ${TALOS_CLOUD_NAMESPACE}
spec:
  holderIdentity: "${LEASE_HOLDER}"
  leaseDurationSeconds: ${LEASE_SECONDS}
  acquireTime: "${renewal}"
  renewTime: "${renewal}"
EOF
        # Confirm what was created: an unverified lease would be held for its
        # whole duration by a run that then reported failure.
        for _ in 1 2 3; do
            state="$(lease_lock_state 2>/dev/null || true)"
            if [ "${state%%|*}" = "${LEASE_HOLDER}" ]; then
                LEASE_RENEWED_RV="${state##*|}"
                return 0
            fi
            sleep 1
        done
        lease_lock_release
        return 1
    fi
    snapshot="$(lease_lock_snapshot)" || return 1
    renew="${snapshot%%|*}"
    duration="$(printf '%s' "${snapshot#*|}" | cut -d'|' -f1)"
    version="${snapshot##*|}"
    [ -n "${renew}" ] && [ -n "${duration}" ] && [ -n "${version}" ] || return 1
    epoch="$(lease_lock_epoch "${renew}")" || return 1
    if [ $((epoch + duration - $(date +%s))) -gt 0 ]; then
        return 1
    fi
    # Expired: take it over. The version is the guard — a holder that renewed
    # since that read has a newer resourceVersion, so this patch fails instead of
    # stealing a live lease.
    payload="$(jq -nc --arg version "${version}" --arg me "${LEASE_HOLDER}" \
        --arg now "${renewal}" --argjson seconds "${LEASE_SECONDS}" '[
            {op: "test", path: "/metadata/resourceVersion", value: $version},
            {op: "add", path: "/spec/holderIdentity", value: $me},
            {op: "add", path: "/spec/acquireTime", value: $now},
            {op: "add", path: "/spec/renewTime", value: $now},
            {op: "add", path: "/spec/leaseDurationSeconds", value: $seconds}
        ]')"
    state="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch lease "${LEASE_NAME}" \
        --type=json -p "${payload}" -o jsonpath='{.metadata.resourceVersion}' 2>/dev/null)" ||
        return 1
    [ -n "${state}" ] || return 1
    LEASE_RENEWED_RV="${state}"
}

# The holder renews while it works: a run longer than the lease would let a
# second one take over in the middle of the first one's writes. The version we
# last wrote ties the renewal to the state this run holds: a takeover or a
# release changed it, so this fails.
lease_lock_renew() {
    local payload now remaining version
    # An expired lease is never renewed back to life: a delayed renewal would
    # otherwise undo the expiry a waiting run has already acted on.
    remaining="$(lease_lock_remaining)" || return 1
    # A renewal lands a request later: one that starts on a lease about to expire
    # can land after it did and revive a lease another run may take over. A run
    # that cannot renew in time stops instead.
    if [ "${remaining}" -le "${LEASE_EXPIRY_MARGIN}" ]; then
        return 1
    fi
    now="$(date -u +%Y-%m-%dT%H:%M:%S.000000Z)"
    payload="$(jq -nc --arg rv "${LEASE_RENEWED_RV}" --arg now "${now}" '[
        {op: "test", path: "/metadata/resourceVersion", value: $rv},
        {op: "add", path: "/spec/renewTime", value: $now}
    ]')"
    version="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch lease "${LEASE_NAME}" \
        --type=json -p "${payload}" -o jsonpath='{.metadata.resourceVersion}' 2>/dev/null)" ||
        return 1
    [ -n "${version}" ] || return 1
    LEASE_RENEWED_RV="${version}"
    if [ -n "${LEASE_RENEWED_RV_FILE}" ]; then
        printf '%s' "${version}" >"${LEASE_RENEWED_RV_FILE}"
    fi
}

lease_lock_renew_loop() {
    while sleep "${LEASE_RENEW_SECONDS}"; do
        # The run that started this loop is gone: stop before renewing a lease
        # nobody is using.
        kill -0 "$$" 2>/dev/null || exit 0
        # Any failed renewal is treated as loss: the lease may already have
        # expired, and working without it is the second run it exists to prevent.
        if ! lease_lock_renew; then
            echo "LEASE LOST: renewal failed; stopping" >&2
            # The shell runs its trap only once the foreground command returns, so
            # a long kubectl exec would keep writing: signal the run, then the
            # children it is waiting on.
            kill -TERM "$$" 2>/dev/null || true
            if command -v pkill >/dev/null 2>&1; then
                pkill -TERM -P "$$" 2>/dev/null || true
            fi
            exit 0
        fi
    done
}

# A release leaves a tombstone holder: an in-flight renewal tests the version it
# wrote, so it fails instead of bringing the released lease back to life.
lease_lock_release() {
    local payload state version
    [ -n "${LEASE_HOLDER}" ] || return 0
    # The renewal runs in a subshell, so the version it last wrote is read back
    # from the file it leaves: the parent's copy is the acquisition's.
    if [ -n "${LEASE_RENEWED_RV_FILE}" ] && [ -s "${LEASE_RENEWED_RV_FILE}" ]; then
        LEASE_RENEWED_RV="$(cat "${LEASE_RENEWED_RV_FILE}")"
    fi
    # A renewal stopped mid-flight may have landed and bumped the version after
    # that file was read: reread the lease and retry on a conflict, and stop
    # once the holder is no longer this run.
    for _ in 1 2 3; do
        state="$(lease_lock_state 2>/dev/null)" || state=""
        if [ -n "$state" ]; then
            if [ "${state%%|*}" != "${LEASE_HOLDER}" ]; then
                return 0
            fi
            version="${state##*|}"
        else
            version="${LEASE_RENEWED_RV}"
        fi
        if [ -z "${version}" ]; then
            # The read did not say who holds it and no version is known: only a
            # confirmed absence lets the release report success.
            if lease_lock_absent; then
                return 0
            fi
            sleep 1
            continue
        fi
        payload="$(jq -nc --arg me "${LEASE_HOLDER}" --arg rv "${version}" '[
            {op: "test", path: "/metadata/resourceVersion", value: $rv},
            {op: "test", path: "/spec/holderIdentity", value: $me},
            {op: "add", path: "/spec/holderIdentity", value: ("released:" + $me)},
            {op: "add", path: "/spec/renewTime", value: "1970-01-01T00:00:00.000000Z"}
        ]')"
        if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch lease "${LEASE_NAME}" \
            --type=json -p "${payload}" >/dev/null 2>&1; then
            LEASE_RENEWED_RV="${version}"
            return 0
        fi
        sleep 1
    done
    printf 'WARN: could not release the lease %s; it stays held until it expires\n' \
        "${LEASE_NAME}" >&2
    return 1
}

# Writes what a run could not clear onto the lease, so the next run refuses
# instead of starting beside it. Only ever called while this run holds the lease.
lease_lock_mark_fence() { # <what>
    local payload version state
    [ -n "$1" ] || return 1
    # A merge patch that carries the resourceVersion is an update with a
    # precondition: it creates the annotations map on a fresh lease, and it
    # cannot land on a lease another run has taken over. The holder is read with
    # it, so a run that lost the lease never annotates the new holder's, and the
    # version is re-read on every attempt because a renewal may have written.
    for _ in 1 2 3; do
        state="$(lease_lock_state 2>/dev/null)" || state=""
        if [ "${state%%|*}" != "${LEASE_HOLDER}" ]; then
            return 1
        fi
        version="${state##*|}"
        if [ -n "${version}" ]; then
            payload="$(jq -nc --arg key "${LEASE_FENCE_ANNOTATION}" --arg value "$1" \
                --arg rv "${version}" \
                '{metadata: {resourceVersion: $rv, annotations: {($key): $value}}}')"
            if "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch lease "${LEASE_NAME}" \
                --type merge -p "${payload}" >/dev/null 2>&1; then
                return 0
            fi
        fi
        sleep 2
    done
    return 1
}

# What a previous run could not clear; empty when there is nothing.
lease_lock_pending_fence() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get lease "${LEASE_NAME}" \
        -o jsonpath="{.metadata.annotations.${LEASE_FENCE_ANNOTATION//./\\.}}" 2>/dev/null
}

# Stops the renewal loop, and nothing else. An EXIT trap runs it on every path:
# a loop left running would keep renewing a lease this run means to let go.
lease_lock_stop_renewing() {
    if [ -n "${LEASE_RENEW_PID}" ]; then
        kill "${LEASE_RENEW_PID}" 2>/dev/null || true
        # Waited for, so an in-flight renewal cannot win after the version below
        # is read: that would leave the release testing a stale one.
        wait "${LEASE_RENEW_PID}" 2>/dev/null || true
        LEASE_RENEW_PID=""
    fi
    # The version the loop last wrote is kept: the release has to test it.
    if [ -n "${LEASE_RENEWED_RV_FILE}" ]; then
        if [ -s "${LEASE_RENEWED_RV_FILE}" ]; then
            LEASE_RENEWED_RV="$(cat "${LEASE_RENEWED_RV_FILE}")"
        fi
        rm -f "${LEASE_RENEWED_RV_FILE}"
        LEASE_RENEWED_RV_FILE=""
    fi
}

# Stops the renewal and releases the lease, unless the caller asks to hold it: a
# run that lost the lease, or one that left a fence up, is not provably the
# holder, and releasing could hand the platform to a run that would start beside
# that fence.
lease_lock_cleanup() { # [hold [<what>]]
    if [ "${1:-release}" = hold ]; then
        # Marked while the lease is still ours, and before the renewal stops: the
        # marker is what the next run refuses on, not the expiry. The guarded
        # patch is harmless when another run owns the lease now.
        if ! lease_lock_mark_fence "${2:-}"; then
            printf 'FATAL: could not record this run'"'"'s fence (%s) on the lease\n' "${2:-}" >&2
            printf 'The next run may start beside it: clear %s before the next backup or restore\n' "${2:-}" >&2
            lease_lock_stop_renewing
            # The run cannot claim success while a fence it cannot record stays
            # up: the exit status is part of the report.
            exit 1
        fi
        lease_lock_stop_renewing
        return 0
    fi
    lease_lock_stop_renewing
    if [ "${LEASE_LOST}" = yes ]; then
        return 0
    fi
    if ! lease_lock_release; then
        printf 'WARN: the lease %s was not released; the next run waits for it to expire\n' \
            "${LEASE_NAME}" >&2
    fi
}

# 0: this run holds the lease. 1: it waited out the holder.
lease_lock_acquire() {
    local deadline said="" holder fence
    deadline=$(($(date +%s) + LEASE_WAIT_SECONDS))
    while :; do
        if lease_lock_take; then
            if ! fence="$(lease_lock_pending_fence)"; then
                lease_lock_release || true
                printf 'FATAL: could not read the lease for a fence a previous run may have left\n' >&2
                exit 1
            fi
            if [ -n "${fence}" ]; then
                lease_lock_release || true
                printf 'FATAL: a previous run left a fence up (%s); clear it, then remove the %s annotation from lease %s\n' \
                    "${fence}" "${LEASE_FENCE_ANNOTATION}" "${LEASE_NAME}" >&2
                exit 1
            fi
            lease_lock_renew_loop &
            LEASE_RENEW_PID=$!
            return 0
        fi
        holder="$(lease_lock_holder 2>/dev/null || true)"
        if [ -n "${holder}" ] && [ "${holder}" != "${said}" ]; then
            said="${holder}"
            printf 'WARN: the %s is held by %s; waiting up to %ss\n' \
                "${LEASE_LABEL}" "${holder}" "${LEASE_WAIT_SECONDS}" >&2
        fi
        if [ "$(date +%s)" -ge "${deadline}" ]; then
            return 1
        fi
        sleep 5
    done
}
