# Assertions shared by the integration suite. Sourced, never executed.
#
# The extension is `.bash` on purpose: `make integration` runs every
# `tests/Integration/**/*.sh` (Makefile:168), and a file under `lib/` is a
# library, not a test.

# curl's "could not resolve host". Worth naming: on this project a refusal and a
# missing DNS entry look identical in `%{http_code}` — both are `000`.
CURL_RESOLVE_FAILED=6

# The one probe image every runtime test runs, pinned by tag and digest.
PROBE_IMAGE="busybox:1.37@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec"

# The pod spec every probe carries, so a probe also starts under the namespace's
# PodSecurity enforcement rather than because it was exempt.
# shellcheck disable=SC2034  # read by the callers that pass it as --overrides
RESTRICTED_OVERRIDES='{"apiVersion":"v1","spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":65534,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"probe","securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},"resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"cpu":"100m","memory":"64Mi"}}}]}}'

assertion_failed() {
    local label="$1" expected="$2" observed="$3"
    printf '%s: expected %s, observed %s\n' "$label" "$expected" "$observed" >&2
    return 1
}

# expect_status <url> <code> [<label>]
expect_status() {
    local url="$1" want="$2"
    local label="${3:-$1}"
    local got rc=0
    got="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null)" || rc=$?
    if [ "$rc" -eq "$CURL_RESOLVE_FAILED" ]; then
        printf '%s: cannot resolve %s — run: make host-dns-check\n' "$label" "$url" >&2
        return 1
    fi
    if [ "$rc" -ne 0 ] && [ "$got" = "000" ]; then
        assertion_failed "$label" "$want" "curl exit $rc"
        return 1
    fi
    [ "$got" = "$want" ] || { assertion_failed "$label" "$want" "$got"; return 1; }
}

# wait_for_status <url> <code> [<seconds>]
# A Recreate deploy answers 503 meanwhile: wait it out.
wait_for_status() {
    local url="$1" want="$2" seconds="${3:-180}"
    local deadline=$(( $(date +%s) + seconds ))
    while :; do
        [ "$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || true)" = "$want" ] && return 0
        [ "$(date +%s)" -lt "$deadline" ] || return 1
        sleep 3
    done
}

# expect_header <url> <Header-Name> [<expected-value>] [<label>]
#
# Called against error responses too, not only 200: a middleware placed after the
# error handler drops headers on the error path, and asserting only the happy
# path would miss exactly that. Never pass a header whose value is a credential.
expect_header() {
    local url="$1" name="$2" want="${3:-}"
    local label="${4:-$1 $2}"
    local headers rc=0 line got
    headers="$(curl -sS -D - -o /dev/null --max-time 10 "$url" 2>/dev/null)" || rc=$?
    if [ "$rc" -eq "$CURL_RESOLVE_FAILED" ]; then
        printf '%s: cannot resolve %s — run: make host-dns-check\n' "$label" "$url" >&2
        return 1
    fi
    line="$(printf '%s\n' "$headers" | grep -i "^${name}:" | head -1 || true)"
    if [ -z "$line" ]; then
        assertion_failed "$label" "$name present" "absent"
        return 1
    fi
    [ -n "$want" ] || return 0
    got="$(printf '%s' "${line#*:}" | tr -d '\r' | sed 's/^[[:space:]]*//')"
    if [ "$(printf '%s' "$got" | tr '[:upper:]' '[:lower:]')" \
        != "$(printf '%s' "$want" | tr '[:upper:]' '[:lower:]')" ]; then
        assertion_failed "$label" "$want" "$got"
        return 1
    fi
}

# run_restricted_probe <namespace> <pod-overrides-json> <command…>
#
# Runs one command in a throwaway pod carrying RESTRICTED_OVERRIDES, returning
# its exit code. The caller asserts on that code, not on the output.
run_restricted_probe() {
    local ns="$1" overrides="$2"
    shift 2
    local pod="probe-$$-$RANDOM" rc=0
    kubectl --kubeconfig ".kube/config" -n "$ns" run "$pod" \
        --image="$PROBE_IMAGE" --restart=Never --rm -i \
        --overrides="$overrides" -- "$@" >/dev/null 2>&1 || rc=$?
    # `--rm` can leave the pod behind when the attach fails; the delete is the
    # guarantee, not the convenience.
    kubectl --kubeconfig ".kube/config" -n "$ns" delete pod "$pod" --ignore-not-found >/dev/null 2>&1 || true
    return "$rc"
}

# run_probe_capture <namespace> <command…>
#
# As run_restricted_probe, but keeps what the command printed: an HTTP status line
# and a refused connection are both non-zero exits for wget.
#
# "The probe never started" is not evidence about a port, and it is what a node
# that cannot pull the probe image produces: an empty log, an unfinished phase.
# So an unfinished or unpullable pod is retried once and then reported as
# `probe-not-started:` — never as a refusal the caller could mistake for a fence.
run_probe_capture() {
    local ns="$1"
    shift 1
    _run_probe_capture "$ns" "" "$@"
}

# run_probe_capture_with <namespace> <pod-overrides-json> <command…>
#
# As run_probe_capture, but with pod overrides: labels, dnsConfig or env the
# caller needs to put the probe inside or outside a fence.
run_probe_capture_with() {
    local ns="$1" overrides="$2"
    shift 2
    local image="$PROBE_IMAGE"
    local cmd_json merged
    cmd_json="$(jq -cn '$ARGS.positional' --args -- "$@")"
    # --overrides replaces the container list kubectl run generated, so the
    # image and command have to travel inside it.
    merged="$(jq -cn --arg img "$image" --argjson cmd "$cmd_json" --argjson o "$overrides" \
        '$o * {spec:{containers:[{name:"probe",image:$img,command:$cmd}]}}')"
    _run_probe_capture "$ns" "$merged" "$@"
}

_run_probe_capture() {
    local ns="$1" overrides="$2"
    shift 2
    local attempt out pod phase waited reason run_err run_args
    for attempt in 1 2; do
        pod="probe-$$-$RANDOM"
        run_args=(kubectl --kubeconfig ".kube/config" -n "$ns" run "$pod"
            --image="$PROBE_IMAGE"
            --restart=Never)
        [ -z "$overrides" ] || run_args+=(--overrides="$overrides")
        if ! run_err="$("${run_args[@]}" -- "$@" 2>&1 >/dev/null)"; then
            : # the reason is what the caller needs; the pod may simply not exist
        fi
        # Poll for a terminal phase: `wait` wants Succeeded, and a refused
        # connection ends the pod as Failed, which would cost the whole timeout.
        waited=0
        phase=""
        while [ "$waited" -lt 40 ]; do
            phase="$(kubectl --kubeconfig ".kube/config" -n "$ns" get pod "$pod" \
                -o jsonpath='{.status.phase}' 2>/dev/null || true)"
            case "$phase" in Succeeded | Failed) break ;; esac
            sleep 1
            waited=$((waited + 1))
        done
        reason="$(kubectl --kubeconfig ".kube/config" -n "$ns" get pod "$pod" \
            -o jsonpath='{.status.containerStatuses[0].state.waiting.reason}' 2>/dev/null || true)"
        if ! out="$(kubectl --kubeconfig ".kube/config" -n "$ns" logs "$pod" 2>&1)"; then
            # A pod that never started has no log: `kubectl` answers with its own
            # complaint, and reading that as output turns a dead pod into a pass.
            out=""
        fi
        kubectl --kubeconfig ".kube/config" -n "$ns" delete pod "$pod" --ignore-not-found >/dev/null 2>&1 || true
        case "$phase" in
            Succeeded | Failed)
                if [ -z "$out" ]; then
                    printf 'probe-not-started: phase=%s reason=%s empty-log' "$phase" "${reason:-none}"
                    return 1
                fi
                printf '%s' "$out"
                [ "$phase" = Succeeded ]
                return $?
                ;;
        esac
        # Only a pull failure is worth a second round: the retry costs another 40 s
        # wait, and a probe that simply could not be created will not be created
        # by asking again.
        case "$reason" in
            ImagePullBackOff | ErrImagePull | ImageInspectError) sleep 2 ;;
            *)
                if [ -n "$run_err" ]; then
                    printf 'probe-not-started: phase=%s reason=create-failed %s' "$phase" "$run_err"
                    return 1
                fi
                ;;
        esac
    done
    printf 'probe-not-started: phase=%s reason=%s' "$phase" "${reason:-none}"
    return 1
}

# probe_from_pod <namespace> <host> <port> <reach|refuse> [<label>]
#
# A refusal is only meaningful beside a control: a probe that fails because the
# name did not resolve is indistinguishable from a denied connection, so the
# caller asserts a `reach` against a known-good target first. `wget` rather than
# `nc -z`, because the latter is not guaranteed across busybox builds.
probe_from_pod() {
    local ns="$1" host="$2" port="$3" want="$4"
    local label="${5:-probe $2:$3}"
    local out rc=0
    # wget exits non-zero for a 404 as well as for a refused connection, so the
    # exit code alone cannot tell "was answered" from "was blocked" — and a
    # control that really means the latter is the whole point of the assertion.
    # No hardened fragment here: the namespace enforces `baseline`, a plain pod is
    # admitted, and the fence under test does not depend on the probe's
    # securityContext. A probe that cannot start proves nothing about a port.
    out="$(run_probe_capture "$ns" \
        wget -T 2 -O /dev/null "http://${host}:${port}/" 2>&1)" || rc=$?
    # A probe that never started says nothing about the port, and the two look
    # alike from here: a refusal has a log, an evicted image does not.
    case "$out" in
        probe-not-started:*)
            assertion_failed "$label" "a probe pod" "${out#probe-not-started: }"
            return 1
            ;;
    esac
    local answered=no
    case "$out" in
        # An HTTP status line means the connection was established and served,
        # whatever the status: that is "answered".
        *"HTTP/"*) answered=yes ;;
        *"can't connect"* | *"Connection refused"* | *"timed out"* | *"Network unreachable"*) ;;
        *) [ "$rc" -eq 0 ] && answered=yes ;;
    esac
    case "$want" in
        reach)
            [ "$answered" = yes ] ||
                { assertion_failed "$label" "answered" "no answer (exit $rc)"; return 1; }
            ;;
        refuse)
            [ "$answered" = no ] ||
                { assertion_failed "$label" "refused" "answered"; return 1; }
            ;;
        *)
            printf '%s: want must be reach or refuse, got %s\n' "$label" "$want" >&2
            return 1
            ;;
    esac
}
