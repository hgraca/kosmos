#!/usr/bin/env bash
# The egress proxy must survive a crash and a cold start.

set -euo pipefail

fail() {
  echo "ARGOCD EGRESS PROXY TEST FAILED: $1" >&2
  exit 1
}

MANIFEST="src/apps/argocd/k8s/egress-proxy.yaml"
[ -f "$MANIFEST" ] || fail "missing $MANIFEST"

echo "    - validating the argocd egress proxy manifest"

conf="$(awk '
  /^  squid\.conf: \|/ { f = 1; next }
  f && /^    / { sub(/^    /, ""); print; next }
  f { exit }
' "$MANIFEST")"
[ -n "$conf" ] || fail "could not extract the squid.conf block"

echo "      - checking the proxy leaves no stale PID file across restarts"
grep -Fqx 'pid_filename none' <<<"$conf" ||
  fail "squid must write no PID file: /tmp survives container restarts and a crashed instance would block every restart"
if grep -Fq 'squid.pid' <<<"$conf"; then
  fail "the PID file in the shared /tmp turns one crash into a permanent crash loop"
fi
if grep -Fq 'cache_dir null' <<<"$conf"; then
  fail "Squid 7 rejects the null cache type and ignores the line"
fi
grep -Fqx 'cache_mem 16 MB' <<<"$conf" ||
  fail "the memory cache must be bounded at 16 MB"

echo "      - checking the proxy can start on a fresh node"
limits="$(awk '
  /^            limits:/ { f = 1; next }
  f && /^              / { print; next }
  f { exit }
' "$MANIFEST")"
grep -Fq 'memory: 256Mi' <<<"$limits" ||
  fail "the limit must clear the prod cold-start peak (above 128Mi); the process idles near 25Mi"
requests="$(awk '
  /^            requests:/ { f = 1; next }
  f && /^              / { print; next }
  f { exit }
' "$MANIFEST")"
grep -Fq 'memory: 64Mi' <<<"$requests" ||
  fail "the memory request must cover the cold start, not only the idle process"
startup="$(awk '
  /^          startupProbe:/ { f = 1; next }
  f && /^            / { print; next }
  f { exit }
' "$MANIFEST")"
[ -n "$startup" ] ||
  fail "a slow cold start must not be killed by the liveness probe"
grep -Fq 'port: http' <<<"$startup" ||
  fail "the startup probe must check the proxy port"
period="$(awk -F': ' '/periodSeconds:/ { print $2; exit }' <<<"$startup")"
threshold="$(awk -F': ' '/failureThreshold:/ { print $2; exit }' <<<"$startup")"
[ "$period" = "5" ] ||
  fail "the startup probe must poll every 5s"
[ "$threshold" = "24" ] ||
  fail "the startup probe must allow 24 failures (120s budget)"

echo "    - the argocd egress proxy manifest is valid"
