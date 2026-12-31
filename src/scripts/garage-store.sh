#!/usr/bin/env bash
# Sourced, never executed: the Garage object store's stop/start and volume-helper
# operations. The drive's files live in Garage, so a backup copies its two volumes
# and a restore puts them back. Both claims are ReadWriteOnce and the store is a
# StatefulSet: it is stopped before a helper mounts the same claims, and started
# again before the drive serves.
#
# Needs: KUBECTL (array), TALOS_CLOUD_NAMESPACE and `fail` in the caller.

GARAGE_STATEFULSET="statefulset/garage"
GARAGE_POD_LABEL="app.kubernetes.io/name=garage"
GARAGE_META_CLAIM="garage-meta-pvc"
GARAGE_DATA_CLAIM="garage-data-pvc"
GARAGE_FOUND_REPLICAS=1
GARAGE_STOPPED=no
# Never taken from the environment: the helper image is always the pinned
# reference read from the Garage manifest, so no override can unpin it.
GARAGE_HELPER_IMAGE=""
# A stop this mechanism made is recorded on the Garage StatefulSet, so a run that
# dies before restarting Garage leaves the pre-stop scale for the next run. The
# record lives here rather than on the lock lease: patching the lease would change
# the resourceVersion the renewal and release are guarded by.
GARAGE_STOP_ANNOTATION="talos-cloud.local/garage-stopped-scale"

garage_stop_record_get() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get "${GARAGE_STATEFULSET}" \
        -o jsonpath="{.metadata.annotations.${GARAGE_STOP_ANNOTATION//./\\.}}" 2>/dev/null ||
        return 1
}

garage_stop_record_set() { # <scale>
    local scale="$1" payload
    payload="$(jq -nc --arg k "${GARAGE_STOP_ANNOTATION}" --arg v "${scale}" \
        '{metadata:{annotations:{($k):$v}}}')"
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch "${GARAGE_STATEFULSET}" \
        --type merge -p "${payload}" >/dev/null 2>&1
}

garage_stop_record_clear() {
    local payload
    payload="$(jq -nc --arg k "${GARAGE_STOP_ANNOTATION}" \
        '{metadata:{annotations:{($k):null}}}')"
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch "${GARAGE_STATEFULSET}" \
        --type merge -p "${payload}" >/dev/null 2>&1
}

garage_image() {
    if [ -z "${GARAGE_HELPER_IMAGE}" ]; then
        GARAGE_HELPER_IMAGE="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/garage/k8s/garage.yaml | head -1)"
        [ -n "${GARAGE_HELPER_IMAGE}" ] ||
            fail "the garage manifests name no pinned busybox to run the volume helper with"
    fi
    printf '%s' "${GARAGE_HELPER_IMAGE}"
}

garage_wait_ready() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" rollout status "${GARAGE_STATEFULSET}" \
        --timeout=300s >/dev/null ||
        return 1
}

# Stops the StatefulSet and waits until its pod (and so its ReadWriteOnce claims)
# have gone. Records what was there, before the request, so the inverse can put
# back exactly that even when the answer to the scale was lost.
garage_stop() {
    local err replicas pods recorded
    if ! err="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get "${GARAGE_STATEFULSET}" 2>&1 >/dev/null)"; then
        case "${err}" in
        *"not found"* | *NotFound*) return 0 ;;
        *) fail "could not ask whether Garage is deployed: ${err}" ;;
        esac
    fi
    if ! replicas="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get "${GARAGE_STATEFULSET}" \
        -o jsonpath='{.spec.replicas}' 2>/dev/null)"; then
        fail "could not read Garage's scale; refusing to stop it blind"
    fi
    if ! [[ "${replicas}" =~ ^[0-9]+$ ]]; then
        fail "Garage's scale '${replicas}' is not a number; refusing to stop it blind"
    fi
    if ! recorded="$(garage_stop_record_get)"; then
        fail "could not read the Garage stop record on the lease; refusing to stop it blind"
    fi
    if [ "${replicas}" = 0 ]; then
        if [[ "${recorded}" =~ ^[1-9][0-9]*$ ]]; then
            printf 'WARN: Garage was left stopped by an interrupted run; restoring scale %s after the copy\n' "${recorded}" >&2
            GARAGE_FOUND_REPLICAS="${recorded}"
            GARAGE_STOPPED=yes
            # A scale-down cut short can still have the pod terminating on its
            # claims: wait for it before the helper mounts them.
            if ! pods="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pod \
                -l "${GARAGE_POD_LABEL}" -o name 2>/dev/null)"; then
                fail "could not ask whether Garage stopped; its volumes are still in use"
            fi
            if [ -n "${pods}" ]; then
                "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=delete pod \
                    -l "${GARAGE_POD_LABEL}" \
                    --field-selector=status.phase!=Succeeded,status.phase!=Failed \
                    --timeout=180s >/dev/null ||
                    fail "Garage did not finish stopping; its volumes are not free to copy"
            fi
            return 0
        fi
        fail "Garage is scaled to 0; start it before copying it (kubectl --kubeconfig .kube/config -n talos-cloud scale statefulset/garage --replicas=1)"
    fi
    if [ -n "${recorded}" ]; then
        garage_stop_record_clear ||
            printf 'WARN: could not clear a stale Garage stop record on the lease\n' >&2
    fi
    garage_stop_record_set "${replicas}" ||
        fail "could not record the Garage stop on the lease; refusing to stop it"
    GARAGE_FOUND_REPLICAS="${replicas}"
    GARAGE_STOPPED=yes
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" scale "${GARAGE_STATEFULSET}" \
        --replicas=0 >/dev/null ||
        fail "could not stop Garage to copy its volumes"
    if ! pods="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pod \
        -l "${GARAGE_POD_LABEL}" -o name 2>/dev/null)"; then
        fail "could not ask whether Garage stopped; its volumes are still in use"
    fi
    if [ -n "${pods}" ]; then
        "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=delete pod \
            -l "${GARAGE_POD_LABEL}" \
            --field-selector=status.phase!=Succeeded,status.phase!=Failed \
            --timeout=180s >/dev/null ||
            fail "Garage did not stop; its volumes are not free to copy"
    fi
}

# Starts Garage again at the scale it was found with and waits until it answers.
# Returns non-zero instead of failing, so a cleanup trap can report it too.
garage_start() {
    local replicas="${GARAGE_FOUND_REPLICAS:-1}"
    if ! [[ "${replicas}" =~ ^[1-9][0-9]*$ ]]; then
        printf 'WARN: Garage stop record is not a positive scale: %s\n' "${replicas}" >&2
        return 1
    fi
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" scale "${GARAGE_STATEFULSET}" \
        --replicas="${replicas}" >/dev/null || return 1
    garage_wait_ready || return 1
    if ! garage_stop_record_clear; then
        printf 'WARN: Garage is up but its stop record could not be cleared on the lease\n' >&2
    fi
    GARAGE_STOPPED=no
    return 0
}

# Removes helpers a dead run left holding the ReadWriteOnce claims, so a new copy
# is never blocked by a pod from a crashed backup or restore.
garage_volume_helper_cleanup() {
    local pods pod name
    if ! pods="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pod \
        -l app.kubernetes.io/name=garage-volume-helper -o name 2>/dev/null)"; then
        printf 'WARN: could not list stale Garage volume helper pods\n' >&2
        return 1
    fi
    for pod in ${pods}; do
        name="${pod#pod/}"
        garage_volume_pod_delete "${name}" || return 1
    done
    return 0
}

# A helper pod that mounts both Garage claims at the paths the StatefulSet uses.
garage_volume_pod_start() { # <name>
    local name="$1" image
    image="$(garage_image)"
    garage_volume_helper_cleanup ||
        fail "could not remove a stale Garage volume helper pod"
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" run "${name}" --restart=Never \
        --image="${image}" \
        --overrides="{\"metadata\":{\"labels\":{\"app.kubernetes.io/name\":\"garage-volume-helper\"}},\"spec\":{\"containers\":[{\"name\":\"garage-helper\",\"image\":\"${image}\",\"command\":[\"sh\",\"-c\",\"sleep 1800\"],\"volumeMounts\":[{\"name\":\"meta\",\"mountPath\":\"/var/lib/garage/meta\"},{\"name\":\"data\",\"mountPath\":\"/var/lib/garage/data\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"meta\",\"persistentVolumeClaim\":{\"claimName\":\"${GARAGE_META_CLAIM}\"}},{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"${GARAGE_DATA_CLAIM}\"}}]}}" \
        >/dev/null || fail "could not start the Garage volume helper"
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=condition=Ready "pod/${name}" \
        --timeout=180s >/dev/null ||
        fail "the Garage volume helper never became ready"
}

garage_volume_pod_delete() { # <name>
    local name="$1" err pods
    # The helper only sleeps; no grace period to spend on it.
    if ! err="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" delete pod "${name}" \
        --ignore-not-found --grace-period=1 2>&1 >/dev/null)"; then
        printf 'WARN: could not delete the Garage helper pod %s: %s\n' "${name}" "${err}" >&2
        return 1
    fi
    if ! pods="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pod "${name}" \
        -o name --ignore-not-found 2>/dev/null)"; then
        printf 'WARN: could not ask whether the Garage helper pod %s stopped\n' "${name}" >&2
        return 1
    fi
    if [ -n "${pods}" ]; then
        "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=delete "pod/${name}" \
            --timeout=120s >/dev/null || {
            printf 'WARN: the Garage helper pod %s did not go\n' "${name}" >&2
            return 1
        }
    fi
    return 0
}
