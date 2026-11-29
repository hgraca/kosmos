# Assertions shared by the integration suite. Sourced, never executed.
#
# The extension is `.bash` on purpose: `make integration` runs every
# `tests/Integration/**/*.sh` (Makefile:168), and a file under `lib/` is a
# library, not a test.

# curl's "could not resolve host". Worth naming: on this project a refusal and a
# missing DNS entry look identical in `%{http_code}` — both are `000`.
CURL_RESOLVE_FAILED=6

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
        --image=busybox:1.37@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec --restart=Never --rm -i \
        --overrides="$overrides" -- "$@" >/dev/null 2>&1 || rc=$?
    # `--rm` can leave the pod behind when the attach fails; the delete is the
    # guarantee, not the convenience.
    kubectl --kubeconfig ".kube/config" -n "$ns" delete pod "$pod" --ignore-not-found >/dev/null 2>&1 || true
    return "$rc"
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
    local rc=0
    run_restricted_probe "$ns" "$RESTRICTED_OVERRIDES" \
        wget -q -T 2 -O /dev/null "http://${host}:${port}/" || rc=$?
    case "$want" in
        reach)
            [ "$rc" -eq 0 ] || { assertion_failed "$label" "reachable (exit 0)" "exit $rc"; return 1; }
            ;;
        refuse)
            [ "$rc" -ne 0 ] || { assertion_failed "$label" "refused (non-zero)" "exit 0"; return 1; }
            ;;
        *)
            printf '%s: want must be reach or refuse, got %s\n' "$label" "$want" >&2
            return 1
            ;;
    esac
}
