#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TRAEFIK SECURITY SECRETS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the traefik security secrets contract"

SECRETS="src/apps/traefik/scripts/set-secrets.sh"
[ -x "$SECRETS" ] || fail "missing or not executable: $SECRETS"

echo "      - checking the bouncer key is declared in the template"
grep -Fq 'CROWDSEC_BOUNCER_KEY=CHANGE_ME_' .env.dist ||
  fail "CROWDSEC_BOUNCER_KEY belongs in .env.dist, unrevealed"
grep -Fq 'CROWDSEC_BOUNCER_KEY' "$SECRETS" ||
  fail "set-secrets must read CROWDSEC_BOUNCER_KEY from the environment"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case " $* " in
  *" get secret crowdsec-bouncer-key "*)
    [ -n "${STUB_STORED_KEY:-}" ] && printf '%s' "$STUB_STORED_KEY" | base64 -w0
    exit "${STUB_GET_EXIT:-0}"
    ;;
  *" get secret crowdsec-keys "*)
    [ -n "${STUB_TALOS_CLOUD_KEY:-}" ] && printf '%s' "$STUB_TALOS_CLOUD_KEY" | base64 -w0
    exit "${STUB_GET_EXIT:-0}"
    ;;
  *" get secret crowdsec-bouncer-applied "*)
    [ -n "${STUB_MARKER:-}" ] && printf '%s' "$STUB_MARKER" | base64 -w0
    exit "${STUB_GET_EXIT:-0}"
    ;;
  *" get deployment "*)
    exit "${STUB_DEPLOY_EXIT:-1}"
    ;;
  *" rollout status "*)
    exit "${STUB_STATUS_EXIT:-0}"
    ;;
  *" create secret "*)
    for arg in "$@"; do
      case "$arg" in
        --from-literal=*) printf '%s\n' "${arg#--from-literal=}" ;;
      esac
    done
    ;;
  *" apply -f - "*)
    cat >> "$STUB_APPLIED"
    ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

sha() { printf '%s' "$1" | sha256sum | awk '{print $1}'; }

run_secrets() {
  : > "$TESTDIR/log"
  : > "$TESTDIR/applied"
  PATH="$TESTDIR/bin:$PATH" \
    STUB_LOG="$TESTDIR/log" STUB_APPLIED="$TESTDIR/applied" \
    TALOS_CLOUD_ENV="${CASE_ENV:-local}" TALOS_CLOUD_NAMESPACE=talos-cloud \
    TRAEFIK_DASHBOARD_PASSWORD="${CASE_PASSWORD:-admin}" \
    CROWDSEC_BOUNCER_KEY="${CASE_BOUNCER:-CHANGE_ME_CROWDSEC_BOUNCER_KEY}" \
    STUB_STORED_KEY="${CASE_STORED_KEY:-}" STUB_TALOS_CLOUD_KEY="${CASE_TALOS_CLOUD_KEY:-}" \
    STUB_MARKER="${CASE_MARKER:-}" STUB_GET_EXIT="${CASE_GET_EXIT:-0}" \
    STUB_DEPLOY_EXIT="${CASE_DEPLOY_EXIT:-1}" STUB_STATUS_EXIT="${CASE_STATUS_EXIT:-0}" \
    bash "$SECRETS" >"$TESTDIR/out" 2>&1
}

echo "      - checking the first apply mints one key and writes both namespaces"
run_secrets || fail "the script should succeed on a fresh cluster"
grep -Fq -- '-n kube-system create secret generic crowdsec-bouncer-key' "$TESTDIR/log" ||
  fail "the bouncer key secret must live in kube-system, where the Traefik pod mounts it"
grep -Fq -- "-n talos-cloud create secret generic crowdsec-keys" "$TESTDIR/log" ||
  fail "the LAPI reads crowdsec-keys from the talos-cloud namespace"
key="$(sed -n 's/^BOUNCER_KEY_traefik=//p' "$TESTDIR/applied" | head -1)"
[ -n "$key" ] || fail "no BOUNCER_KEY_traefik was written"
[ "${#key}" -ge 32 ] || fail "the generated bouncer key must be at least 32 characters, got ${#key}"
if grep -Fq "$key" "$TESTDIR/out"; then
  fail "the bouncer key must never be printed to stdout"
fi
count="$(grep -c '^BOUNCER_KEY_traefik=' "$TESTDIR/applied")"
[ "$count" -eq 2 ] ||
  fail "the same key must reach both namespaces, got $count writes"
grep -Fq "key-sha256=$(sha "$key")" "$TESTDIR/applied" ||
  fail "the applied-key marker must record the key hash"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "a fresh apply has nothing to restart"
fi

echo "      - checking a stored key is reused without a restart"
stored="$(openssl rand -hex 32)"
CASE_STORED_KEY="$stored" CASE_MARKER="$(sha "$stored")" run_secrets ||
  fail "a re-apply must keep the stored key"
applied_key="$(sed -n 's/^BOUNCER_KEY_traefik=//p' "$TESTDIR/applied" | head -1)"
[ "$applied_key" = "$stored" ] ||
  fail "a re-apply regenerated the bouncer key, deregistering the bouncer until restart"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "an unchanged key must not restart the pods"
fi
if grep -Fq 'create secret generic crowdsec-bouncer-applied' "$TESTDIR/log"; then
  fail "an unchanged key must not rewrite the applied-key marker"
fi

echo "      - checking the talos-cloud copy is the fallback when one Secret is lost"
CASE_STORED_KEY="" CASE_TALOS_CLOUD_KEY="$stored" CASE_MARKER="$(sha "$stored")" run_secrets ||
  fail "a re-apply must keep the key the other Secret still holds"
applied_key="$(sed -n 's/^BOUNCER_KEY_traefik=//p' "$TESTDIR/applied" | head -1)"
[ "$applied_key" = "$stored" ] ||
  fail "losing one Secret must not mint a key the LAPI still rejects"
if grep -Fq 'rollout restart' "$TESTDIR/log"; then
  fail "recreating a lost Secret is not a key rotation"
fi

echo "      - checking a rotated key restarts both and records the new hash"
newkey="$(openssl rand -hex 32)"
CASE_STORED_KEY="$stored" CASE_MARKER="$(sha "$stored")" CASE_BOUNCER="$newkey" \
  CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "a rotated key must succeed"
applied_key="$(sed -n 's/^BOUNCER_KEY_traefik=//p' "$TESTDIR/applied" | head -1)"
[ "$applied_key" = "$newkey" ] || fail "the new key must reach both Secrets"
grep -Fq 'rollout restart deployment/crowdsec-lapi' "$TESTDIR/log" ||
  fail "the LAPI restarts so its entrypoint registers the new key"
grep -Fq -- '-n kube-system rollout restart deployment/traefik' "$TESTDIR/log" ||
  fail "Traefik must restart to reread the mounted key file"
grep -Fq "key-sha256=$(sha "$newkey")" "$TESTDIR/applied" ||
  fail "the marker must record the newly applied key hash"
for rollout in "deployment/crowdsec-lapi" "deployment/traefik"; do
  grep -Fq "rollout status $rollout" "$TESTDIR/log" ||
    fail "the marker waits for $rollout to finish rolling out"
done
status_line="$(grep -n 'rollout status deployment/traefik' "$TESTDIR/log" | cut -d: -f1 | head -1)"
marker_line="$(grep -n 'create secret generic crowdsec-bouncer-applied' "$TESTDIR/log" | cut -d: -f1 | head -1)"
[ "$status_line" -lt "$marker_line" ] ||
  fail "the marker must be written only after both rollouts completed"

echo "      - checking a blocked rollout leaves the marker stale"
CASE_STORED_KEY="$stored" CASE_MARKER="$(sha "$stored")" CASE_BOUNCER="$(openssl rand -hex 32)" \
  CASE_DEPLOY_EXIT=0 CASE_STATUS_EXIT=1 run_secrets &&
  fail "a blocked rollout must fail the script" || true
if grep -Fq 'key-sha256=' "$TESTDIR/applied"; then
  fail "a blocked rollout must not record the marker, or retries are suppressed"
fi

echo "      - checking a partial secret update is repaired on the next run"
CASE_STORED_KEY="$newkey" CASE_TALOS_CLOUD_KEY="$stored" CASE_MARKER="$(sha "$stored")" \
  CASE_BOUNCER="$newkey" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "a half-written pair must be repaired"
applied_key="$(sed -n 's/^BOUNCER_KEY_traefik=//p' "$TESTDIR/applied" | head -1)"
[ "$applied_key" = "$newkey" ] || fail "the lagging Secret must be updated"
grep -Fq 'rollout restart deployment/crowdsec-lapi' "$TESTDIR/log" ||
  fail "an old marker means the pods may not hold the new key: restart them"
grep -Fq "key-sha256=$(sha "$newkey")" "$TESTDIR/applied" ||
  fail "the marker catches up once the restart is issued"

echo "      - checking a crash before the marker restarts again on the next run"
CASE_STORED_KEY="$newkey" CASE_TALOS_CLOUD_KEY="$newkey" CASE_MARKER="$(sha "$stored")" \
  CASE_BOUNCER="$newkey" CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "the retry after a crash must succeed"
grep -Fq 'rollout restart deployment/crowdsec-lapi' "$TESTDIR/log" ||
  fail "the marker is written only after the restarts, so a retry restarts again"

echo "      - checking lost Secrets with a marker still rotate"
CASE_STORED_KEY="" CASE_TALOS_CLOUD_KEY="" CASE_MARKER="$(sha "$stored")" \
  CASE_DEPLOY_EXIT=0 run_secrets ||
  fail "both Secrets lost must still publish a usable key"
applied_key="$(sed -n 's/^BOUNCER_KEY_traefik=//p' "$TESTDIR/applied" | head -1)"
[ -n "$applied_key" ] && [ "$applied_key" != "$stored" ] ||
  fail "with no key to reuse a new one must be minted"
grep -Fq 'rollout restart deployment/crowdsec-lapi' "$TESTDIR/log" ||
  fail "the LAPI restarts to register the new key"

echo "      - checking an unreadable secret stops before writing"
if CASE_STORED_KEY="" CASE_MARKER="" CASE_GET_EXIT=1 run_secrets; then
  fail "a failed read must stop the script rather than mint a divergent key"
fi
if [ -s "$TESTDIR/applied" ]; then
  fail "an unreadable secret must not be overwritten"
fi

echo "      - checking the placeholder is the generate-and-keep signal anywhere"
CASE_ENV=staging CASE_PASSWORD=secret CASE_BOUNCER=CHANGE_ME_CROWDSEC_BOUNCER_KEY run_secrets ||
  fail "a shared instance must mint and keep a key when the placeholder is set"
minted="$(sed -n 's/^BOUNCER_KEY_traefik=//p' "$TESTDIR/applied" | head -1)"
[ "${#minted}" -ge 32 ] ||
  fail "staging must mint a real key, not store the placeholder"
if grep -Fq 'CHANGE_ME' "$TESTDIR/applied"; then
  fail "the template placeholder must never reach a Secret"
fi

echo "      - checking local keeps applying with the placeholder"
CASE_ENV=local CASE_BOUNCER=CHANGE_ME_CROWDSEC_BOUNCER_KEY run_secrets ||
  fail "local is one developer's cluster: the placeholder stays usable"

echo "    - the traefik security secrets contract is valid"
