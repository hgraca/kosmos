#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TALK SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the talk secrets contract"

SECRETS="src/apps/talk/scripts/set-secrets.sh"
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
      *".data.signaling-secret"*) [ -n "${STUB_STORED_SIGNALING:-}" ] && printf '%s' "$STUB_STORED_SIGNALING" | base64 -w0 ;;
      *".data.turn-secret"*) [ -n "${STUB_STORED_TURN:-}" ] && printf '%s' "$STUB_STORED_TURN" | base64 -w0 ;;
      *".data.internal-secret"*) [ -n "${STUB_STORED_INTERNAL:-}" ] && printf '%s' "$STUB_STORED_INTERNAL" | base64 -w0 ;;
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
    TALK_SIGNALING_SECRET="${CASE_SIGNALING:-}" \
    TALK_TURN_SECRET="${CASE_TURN:-}" \
    TALK_INTERNAL_SECRET="${CASE_INTERNAL:-}" \
    STUB_STORED_SIGNALING="${CASE_STORED_SIGNALING:-}" \
    STUB_STORED_TURN="${CASE_STORED_TURN:-}" \
    STUB_STORED_INTERNAL="${CASE_STORED_INTERNAL:-}" \
    STUB_GET_EXIT="${CASE_GET_EXIT:-0}" \
    STUB_DEPLOY_EXIT="${CASE_DEPLOY_EXIT:-1}" \
    bash "$SECRETS" >"$TESTDIR/out" 2>&1
}

echo "      - checking the template declares the three variables unrevealed"
for var in TALK_SIGNALING_SECRET TALK_TURN_SECRET TALK_INTERNAL_SECRET; do
  grep -Fq "${var}=CHANGE_ME_" .env.dist ||
    fail "${var} belongs in .env.dist, unrevealed"
done

echo "      - checking the three secrets are generated where none exist"
CASE_SIGNALING="CHANGE_ME_TALK_SIGNALING_SECRET" \
  CASE_TURN="CHANGE_ME_TALK_TURN_SECRET" \
  CASE_INTERNAL="CHANGE_ME_TALK_INTERNAL_SECRET" run_secrets ||
  fail "the script should generate the three secrets where none exist"
for key in signaling-secret turn-secret internal-secret; do
  value="$(sed -n "s/^${key}=//p" "$TESTDIR/applied")"
  [[ "$value" =~ ^[0-9a-f]{64}$ ]] ||
    fail "the generated ${key} must be 32 random bytes of hex, got ${value}"
done

echo "      - checking stored secrets are reused, so both sides keep agreeing"
sig="$(openssl rand -hex 32)"
turn="$(openssl rand -hex 32)"
internal="$(openssl rand -hex 32)"
CASE_SIGNALING="CHANGE_ME_TALK_SIGNALING_SECRET" \
  CASE_TURN="CHANGE_ME_TALK_TURN_SECRET" \
  CASE_INTERNAL="CHANGE_ME_TALK_INTERNAL_SECRET" \
  CASE_STORED_SIGNALING="$sig" CASE_STORED_TURN="$turn" CASE_STORED_INTERNAL="$internal" \
  run_secrets || fail "a re-apply must keep the stored secrets"
[ "$(sed -n 's/^signaling-secret=//p' "$TESTDIR/applied")" = "$sig" ] ||
  fail "a re-apply regenerated the signaling secret"
[ "$(sed -n 's/^turn-secret=//p' "$TESTDIR/applied")" = "$turn" ] ||
  fail "a re-apply regenerated the TURN secret"
[ "$(sed -n 's/^internal-secret=//p' "$TESTDIR/applied")" = "$internal" ] ||
  fail "a re-apply regenerated the internal secret"

echo "      - checking an unchanged secret does not restart the pods"
CASE_SIGNALING="$sig" CASE_TURN="$turn" CASE_INTERNAL="$internal" \
  CASE_STORED_SIGNALING="$sig" CASE_STORED_TURN="$turn" CASE_STORED_INTERNAL="$internal" \
  CASE_DEPLOY_EXIT=0 run_secrets || fail "the script should succeed with the deployments present"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "an unchanged secret must not restart the talk pods"
fi

echo "      - checking a rotated secret rolls both pods that read it"
rotated="$(openssl rand -hex 32)"
CASE_SIGNALING="$rotated" CASE_TURN="$turn" CASE_INTERNAL="$internal" \
  CASE_STORED_SIGNALING="$sig" CASE_STORED_TURN="$turn" CASE_STORED_INTERNAL="$internal" \
  CASE_DEPLOY_EXIT=0 run_secrets || fail "the script should succeed on rotation"
[ "$(sed -n 's/^signaling-secret=//p' "$TESTDIR/applied")" = "$rotated" ] ||
  fail "the rotated signaling secret must be the value applied"
grep -Fq 'rollout restart deployment/talk' "$TESTDIR/log" ||
  fail "a rotated secret reaches the backend only through a new pod"
grep -Fq 'rollout restart deployment/talk-turn' "$TESTDIR/log" ||
  fail "a rotated secret reaches coturn only through a new pod"

echo "      - checking an unreadable Secret is an error, not a reason to generate one"
CASE_SIGNALING="" CASE_GET_EXIT=1 run_secrets &&
  fail "a failed read must stop the script rather than mint divergent secrets" || true
if [ -s "$TESTDIR/applied" ]; then
  fail "an unreadable Secret must not be overwritten with new values"
fi
grep -Fq 'ERROR: could not read talk-credentials' "$TESTDIR/out" ||
  fail "an unreadable Secret must say why the apply stopped"

echo "      - checking a stored secret that is too short is refused"
CASE_SIGNALING="" CASE_TURN="" CASE_INTERNAL="" \
  CASE_STORED_SIGNALING="too-short" CASE_STORED_TURN="too-short" CASE_STORED_INTERNAL="too-short" \
  run_secrets &&
  fail "short secrets must be refused: TURN rejects them after the apply looked fine" || true
if [ -s "$TESTDIR/applied" ]; then
  fail "a refused secret must not be written to the cluster"
fi

echo "    - the talk secrets contract is valid"
