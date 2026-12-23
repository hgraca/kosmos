#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TALK CONFIG TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the talk Janus configuration renderer"

CONFIG="src/apps/talk/scripts/set-config.sh"
[ -x "$CONFIG" ] || fail "missing or not executable: $CONFIG"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case " $* " in
  *" get secret talk-credentials "*)
    [ -z "${STUB_INTERNAL:-}" ] || printf '%s' "$STUB_INTERNAL" | base64 -w0
    exit "${STUB_GET_EXIT:-0}"
    ;;
  *" get secret talk-janus-config "*)
    [ -z "${STUB_STORED:-}" ] || printf '%s' "$STUB_STORED" | base64 -w0
    ;;
  *" create secret "*)
    for arg in "$@"; do
      case "$arg" in
        --from-file=janus.jcfg=*) cp "${arg#--from-file=janus.jcfg=}" "$STUB_RENDERED" ;;
      esac
    done
    printf 'apiVersion: v1\nkind: Secret\n'
    ;;
  *" get deployment "*)
    exit "${STUB_DEPLOY_EXIT:-1}"
    ;;
  *" apply -f - "*)
    cat >/dev/null
    ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_config() {
  : >"$TESTDIR/log"
  : >"$TESTDIR/rendered"
  PATH="$TESTDIR/bin:$PATH" \
    STUB_LOG="$TESTDIR/log" STUB_RENDERED="$TESTDIR/rendered" \
    TALOS_CLOUD_NAMESPACE=talos-cloud \
    STUB_INTERNAL="${CASE_INTERNAL:-}" \
    STUB_STORED="${CASE_STORED:-}" \
    STUB_GET_EXIT="${CASE_GET_EXIT:-0}" \
    STUB_DEPLOY_EXIT="${CASE_DEPLOY_EXIT:-1}" \
    bash "$CONFIG" >"$TESTDIR/out" 2>&1
}

internal="$(openssl rand -hex 32)"

echo "      - checking the internal secret is rendered into Janus's TURN REST API key"
CASE_INTERNAL="$internal" run_config ||
  fail "the script should render the configuration when talk-credentials exists"
grep -Fq "turn_rest_api_key = \"${internal}\"" "$TESTDIR/rendered" ||
  fail "the rendered Janus config must carry the internal secret"
if grep -Fq 'INTERNAL_SECRET' "$TESTDIR/rendered"; then
  fail "the placeholder must not survive into the rendered config"
fi
rendered="$(cat "$TESTDIR/rendered")"

echo "      - checking an unchanged configuration does not restart the backend"
CASE_INTERNAL="$internal" CASE_STORED="$rendered" \
  CASE_DEPLOY_EXIT=0 run_config ||
  fail "the script should succeed with the deployment present"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "an unchanged config must not restart the backend"
fi

echo "      - checking a changed configuration rolls the pod that mounts it"
CASE_INTERNAL="$internal" \
  CASE_STORED="an-older-config" \
  CASE_DEPLOY_EXIT=0 run_config ||
  fail "the script should succeed on a changed configuration"
grep -Fq 'rollout restart deployment/talk' "$TESTDIR/log" ||
  fail "a changed subPath Secret reaches the pod only through a new one"

echo "      - checking a missing or unreadable Secret is an error"
CASE_INTERNAL="" run_config &&
  fail "a missing talk-credentials must stop the render" || true
grep -Fq 'Talk config: talk-credentials is missing' "$TESTDIR/out" ||
  fail "a missing talk-credentials must say what is missing"
CASE_INTERNAL="$internal" CASE_GET_EXIT=1 run_config &&
  fail "a failed read must stop the render" || true
grep -Fq 'Talk config: could not read talk-credentials' "$TESTDIR/out" ||
  fail "an unreadable talk-credentials must say why the render stopped"
if grep -Fq 'create secret' "$TESTDIR/log"; then
  fail "no configuration may be written when its secret cannot be read"
fi

echo "    - the talk Janus configuration renderer is valid"
