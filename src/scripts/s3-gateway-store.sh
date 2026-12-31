#!/usr/bin/env bash
# Sourced, never executed: the S3 gateway's stop/start and volume-helper
# operations. The gateway's state volume holds the member credentials, bucket
# records and usage counters, so a backup copies it with the gateway stopped.
#
# A stop this mechanism made is recorded on the Deployment, so a run that dies
# before restarting the gateway leaves the pre-stop scale for the next run.
S3_GATEWAY_DEPLOYMENT="deployment/s3-gateway"
S3_GATEWAY_POD_LABEL="app.kubernetes.io/name=s3-gateway"
S3_GATEWAY_CLAIM="s3-gateway-state-pvc"
S3_GATEWAY_FOUND_REPLICAS=1
S3_GATEWAY_STOPPED=no
S3_GATEWAY_HELPER_POD=""
S3_GATEWAY_STOP_ANNOTATION="talos-cloud.local/s3-gateway-stopped-scale"
S3_GATEWAY_HELPER_IMAGE=""

s3_gateway_stop_record_get() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get "${S3_GATEWAY_DEPLOYMENT}" \
        -o jsonpath="{.metadata.annotations.${S3_GATEWAY_STOP_ANNOTATION//./\\.}}" 2>/dev/null ||
        return 1
}

s3_gateway_stop_record_set() { # <scale>
    local payload
    payload="$(jq -nc --arg k "${S3_GATEWAY_STOP_ANNOTATION}" --arg v "$1" '{metadata:{annotations:{($k): $v}}}')" ||
        return 1
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch "${S3_GATEWAY_DEPLOYMENT}" \
        --type merge -p "${payload}" >/dev/null
}

s3_gateway_stop_record_clear() {
    local payload
    payload="$(jq -nc --arg k "${S3_GATEWAY_STOP_ANNOTATION}" '{metadata:{annotations:{($k): null}}}')" ||
        return 1
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" patch "${S3_GATEWAY_DEPLOYMENT}" \
        --type merge -p "${payload}" >/dev/null
}

s3_gateway_deployed() {
    local err
    if err="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get "${S3_GATEWAY_DEPLOYMENT}" 2>&1 >/dev/null)"; then
        return 0
    fi
    case "${err}" in
        *"not found"* | *NotFound*) return 1 ;;
        *) fail "could not ask whether the S3 gateway is deployed: ${err}" ;;
    esac
}

s3_gateway_image() {
    if [ -z "${S3_GATEWAY_HELPER_IMAGE}" ]; then
        S3_GATEWAY_HELPER_IMAGE="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/s3-gateway/k8s/deployment.yaml | head -1)"
        [ -n "${S3_GATEWAY_HELPER_IMAGE}" ] ||
            fail "the s3-gateway manifests name no pinned busybox to run the volume helper with"
    fi
    printf '%s' "${S3_GATEWAY_HELPER_IMAGE}"
}

s3_gateway_wait_ready() {
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" rollout status "${S3_GATEWAY_DEPLOYMENT}" \
        --timeout=180s >/dev/null
}

# Stops the gateway at its current scale and records that scale on the
# Deployment; a gateway that is not deployed is nothing to stop.
s3_gateway_stop() {
    if ! s3_gateway_deployed; then
        return 0
    fi
    if ! replicas="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get "${S3_GATEWAY_DEPLOYMENT}" \
        -o jsonpath='{.spec.replicas}' 2>/dev/null)"; then
        fail "could not read the S3 gateway's scale; refusing to stop it blind"
    fi
    [[ "${replicas}" =~ ^[0-9]+$ ]] ||
        fail "the S3 gateway's scale '${replicas}' is not a number; refusing to stop it blind"
    if ! recorded="$(s3_gateway_stop_record_get)"; then
        fail "could not read the S3 gateway stop record; refusing to stop it blind"
    fi
    if [ "${replicas}" = "0" ]; then
        if [[ "${recorded}" =~ ^[1-9][0-9]*$ ]]; then
            printf 'WARN: the S3 gateway was left stopped by an interrupted run; restoring scale %s after the copy\n' "${recorded}" >&2
            S3_GATEWAY_FOUND_REPLICAS="${recorded}"
            S3_GATEWAY_STOPPED=yes
            if ! pods="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pods \
                -l "${S3_GATEWAY_POD_LABEL}" -o name 2>/dev/null)"; then
                fail "could not ask whether the S3 gateway stopped; its volume is still in use"
            fi
            if [ -n "${pods}" ]; then
                "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=delete pod \
                    -l "${S3_GATEWAY_POD_LABEL}" \
                    --field-selector=status.phase!=Succeeded,status.phase!=Failed \
                    --timeout=180s >/dev/null ||
                    fail "the S3 gateway did not finish stopping; its volume is not free to copy"
            fi
            return 0
        fi
        fail "the S3 gateway is scaled to 0; start it before copying it (kubectl --kubeconfig .kube/config -n talos-cloud scale deployment/s3-gateway --replicas=1)"
    fi
    if [ -n "${recorded}" ]; then
        s3_gateway_stop_record_clear ||
            printf 'WARN: could not clear a stale S3 gateway stop record\n' >&2
    fi
    S3_GATEWAY_FOUND_REPLICAS="${replicas}"
    S3_GATEWAY_STOPPED=yes
    s3_gateway_stop_record_set "${replicas}" ||
        fail "could not record the S3 gateway stop; refusing to stop it"
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" scale "${S3_GATEWAY_DEPLOYMENT}" \
        --replicas=0 >/dev/null || fail "could not stop the S3 gateway to copy its state"
    if ! pods="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pods \
        -l "${S3_GATEWAY_POD_LABEL}" -o name 2>/dev/null)"; then
        fail "could not ask whether the S3 gateway stopped; its volume is still in use"
    fi
    if [ -n "${pods}" ]; then
        "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=delete pod \
            -l "${S3_GATEWAY_POD_LABEL}" \
            --field-selector=status.phase!=Succeeded,status.phase!=Failed \
            --timeout=180s >/dev/null ||
            fail "the S3 gateway did not finish stopping; its volume is not free to copy"
    fi
}

s3_gateway_start() {
    local replicas="${S3_GATEWAY_FOUND_REPLICAS:-1}"
    if ! [[ "${replicas}" =~ ^[1-9][0-9]*$ ]]; then
        printf 'WARN: S3 gateway stop record is not a positive scale: %s\n' "${replicas}" >&2
        replicas=1
    fi
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" scale "${S3_GATEWAY_DEPLOYMENT}" \
        --replicas="${replicas}" >/dev/null || return 1
    s3_gateway_wait_ready || return 1
    if ! s3_gateway_stop_record_clear; then
        printf 'WARN: the S3 gateway is up but its stop record could not be cleared\n' >&2
    fi
    S3_GATEWAY_STOPPED=no
}

s3_gateway_volume_pod_delete() { # <name>
    local name="$1" err
    if ! err="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" delete pod --ignore-not-found "${name}" 2>&1 >/dev/null)"; then
        printf 'WARN: could not delete the S3 gateway helper pod %s: %s\n' "${name}" "${err}" >&2
        return 1
    fi
    if ! err="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pod "${name}" 2>&1 >/dev/null)"; then
        case "${err}" in
            *"not found"* | *NotFound*) return 0 ;;
        esac
        printf 'WARN: could not ask whether the S3 gateway helper pod %s stopped: %s\n' "${name}" "${err}" >&2
        return 1
    fi
    if [ -n "$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pod "${name}" -o name 2>/dev/null)" ]; then
        "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=delete "pod/${name}" \
            --timeout=60s >/dev/null 2>&1 ||
            { printf 'WARN: the S3 gateway helper pod %s did not go\n' "${name}" >&2; return 1; }
    fi
}

s3_gateway_volume_helper_cleanup() {
    local names name
    if ! names="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" get pods \
        -l app.kubernetes.io/name=s3-gateway-volume-helper -o name 2>/dev/null)"; then
        printf 'WARN: could not list stale S3 gateway volume helper pods\n' >&2
        return 1
    fi
    while IFS= read -r name; do
        [ -n "${name}" ] || continue
        name="${name#pod/}"
        s3_gateway_volume_pod_delete "${name}" || return 1
    done <<<"${names}"
}

# A helper pod that mounts the gateway's state claim at the path its pod uses.
s3_gateway_volume_pod_start() { # <name>
    local name="$1" image
    image="$(s3_gateway_image)"
    s3_gateway_volume_helper_cleanup ||
        fail "could not remove a stale S3 gateway volume helper pod"
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" run "${name}" --restart=Never \
        --image="${image}" \
        --labels="app.kubernetes.io/name=s3-gateway-volume-helper" \
        --overrides="{\"spec\":{\"containers\":[{\"name\":\"s3-gateway-helper\",\"image\":\"${image}\",\"command\":[\"sh\",\"-c\",\"sleep 1800\"],\"volumeMounts\":[{\"name\":\"state\",\"mountPath\":\"/state\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"state\",\"persistentVolumeClaim\":{\"claimName\":\"${S3_GATEWAY_CLAIM}\"}}]}}" \
        >/dev/null || fail "could not start the S3 gateway volume helper"
    "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE}" wait --for=condition=Ready "pod/${name}" \
        --timeout=120s >/dev/null || fail "the S3 gateway volume helper never became ready"
}
