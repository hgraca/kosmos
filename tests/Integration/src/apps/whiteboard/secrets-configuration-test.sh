#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WHITEBOARD SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the whiteboard secrets contract"

SECRETS="src/apps/whiteboard/scripts/set-secrets.sh"
[ -x "$SECRETS" ] || fail "missing or not executable: $SECRETS"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case " $* " in
  *" get secret "*)
    case " $* " in
      *".data.jwt-secret"*) [ -n "${STUB_STORED_JWT:-}" ] && printf '%s' "$STUB_STORED_JWT" | base64 -w0 ;;
    esac
    exit "${STUB_GET_EXIT:-0}"
    ;;
  *" create secret "*)
    for arg in "$@"; do
      case "$arg" in
        --from-literal=*) printf '%s\n' "${arg#--from-literal=}" ;;
      esac
    done
    ;;
  *" get deployment "*)
    exit "${STUB_DEPLOY_EXIT:-1}"
    ;;
  *" apply -f - "*)
    cat > "$STUB_APPLIED"
    ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_secrets() {
  : > "$TESTDIR/log"
  : > "$TESTDIR/applied"
  PATH="$TESTDIR/bin:$PATH" \
    STUB_LOG="$TESTDIR/log" STUB_APPLIED="$TESTDIR/applied" \
    TALOS_CLOUD_NAMESPACE=talos-cloud \
    WHITEBOARD_JWT_SECRET="${CASE_JWT:-}" \
    STUB_STORED_JWT="${CASE_STORED_JWT:-}" STUB_GET_EXIT="${CASE_GET_EXIT:-0}" \
    STUB_DEPLOY_EXIT="${CASE_DEPLOY_EXIT:-1}" \
    bash "$SECRETS" >"$TESTDIR/out" 2>&1
}

echo "      - checking the template declares the JWT variable unrevealed"
grep -Fq 'WHITEBOARD_JWT_SECRET=CHANGE_ME_' .env.dist ||
  fail "WHITEBOARD_JWT_SECRET belongs in .env.dist, unrevealed"

echo "      - checking the template value is never stored"
CASE_JWT="CHANGE_ME_WHITEBOARD_JWT_SECRET" CASE_STORED_JWT="" run_secrets ||
  fail "the script should generate a secret where none exists"
generated="$(sed -n 's/^jwt-secret=//p' "$TESTDIR/applied")"
[[ "$generated" =~ ^[0-9a-f]{64}$ ]] ||
  fail "the generated secret must be 32 random bytes of hex, got ${generated}"

echo "      - checking a stored secret is reused, so both sides keep agreeing"
stored="$(openssl rand -hex 32)"
CASE_JWT="CHANGE_ME_WHITEBOARD_JWT_SECRET" CASE_STORED_JWT="$stored" run_secrets ||
  fail "a re-apply must keep the stored secret"
kept="$(sed -n 's/^jwt-secret=//p' "$TESTDIR/applied")"
[ "$kept" = "$stored" ] ||
  fail "a re-apply regenerated the JWT secret, which breaks whiteboards until both restart"

echo "      - checking a rotated secret rolls the pod that reads it"
CASE_JWT="$stored" CASE_STORED_JWT="$stored" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed with the deployment present"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "an unchanged secret must not restart the collaboration server"
fi
rotated="$(openssl rand -hex 32)"
CASE_JWT="$rotated" CASE_STORED_JWT="$stored" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the script should succeed on rotation"
grep -Fq 'rollout restart deployment/whiteboard' "$TESTDIR/log" ||
  fail "a rotated secret reaches the container only through a new pod"
applied_rotated="$(sed -n 's/^jwt-secret=//p' "$TESTDIR/applied")"
[ "$applied_rotated" = "$rotated" ] || fail "the rotated secret must be the value applied"

echo "      - checking an unreadable Secret is an error, not a reason to generate one"
CASE_JWT="" CASE_GET_EXIT=1 run_secrets &&
  fail "a failed read must stop the script rather than mint a divergent secret" || true
if [ -s "$TESTDIR/applied" ]; then
  fail "an unreadable Secret must not be overwritten with a new value"
fi
grep -Fq 'ERROR: could not read whiteboard-credentials' "$TESTDIR/out" ||
  fail "an unreadable Secret must say why the apply stopped"

echo "      - checking a stored secret that is too short is refused"
CASE_JWT="" CASE_STORED_JWT="too-short" run_secrets &&
  fail "a short JWT secret must be refused: whiteboard rejects it after the apply looked fine" || true
if [ -s "$TESTDIR/applied" ]; then
  fail "a refused secret must not be written to the cluster"
fi

echo "    - the whiteboard secrets contract is valid"
