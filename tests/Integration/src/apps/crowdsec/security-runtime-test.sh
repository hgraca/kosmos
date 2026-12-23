#!/usr/bin/env bash
# requires-cluster: probes the live edge middlewares and CrowdSec wiring
# A manifest that was applied is not a middleware that is attached. In local the
# client address is the k3d proxy and trusted, so a browser cannot prove a ban;
# what this asserts is the wiring every ban depends on.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
  echo "SECURITY RUNTIME TEST FAILED: $1" >&2
  exit 1
}

KUBECTL=(kubectl --kubeconfig ".kube/config")

echo "    - probing the running edge security stack"

echo "      - checking the platform still serves through the middleware chain"
wait_for_status "https://talos-cloud.local/healthz" 200 60 ||
  fail "the portal did not answer — an edge middleware may be failing every request"

echo "      - checking the entrypoint middlewares exist in the cluster"
for mw in security-blocklist security-reputation security-crowdsec; do
  "${KUBECTL[@]}" -n talos-cloud get middleware "$mw" >/dev/null 2>&1 ||
    fail "the $mw middleware is not present in talos-cloud"
done

echo "      - checking the running Traefik carries the chain at websecure"
traefik_args="$("${KUBECTL[@]}" -n kube-system get deploy traefik \
  -o jsonpath='{.spec.template.spec.containers[0].args}')"
grep -Fq -- '--entryPoints.websecure.http.middlewares=talos-cloud-security-blocklist@kubernetescrd,talos-cloud-security-reputation@kubernetescrd,talos-cloud-security-crowdsec@kubernetescrd' \
  <<<"$traefik_args" ||
  fail "Traefik is not serving the three filters at the websecure entrypoint in order"

echo "      - checking the access log is JSON carrying User-Agent"
traefik_logs="$("${KUBECTL[@]}" -n kube-system logs deploy/traefik --tail=300)"
grep -Fq '"request_User-Agent"' <<<"$traefik_logs" ||
  fail "no JSON access log with request_User-Agent — CrowdSec's traefik parser needs it"
if grep -Fq '"request_Authorization"' <<<"$traefik_logs"; then
  fail "an Authorization header reached the access log"
fi

echo "      - checking the CrowdSec pod pair is ready"
"${KUBECTL[@]}" -n talos-cloud rollout status deployment/crowdsec-lapi --timeout=120s >/dev/null 2>&1 ||
  fail "crowdsec-lapi is not ready"
"${KUBECTL[@]}" -n talos-cloud rollout status daemonset/crowdsec-agent --timeout=120s >/dev/null 2>&1 ||
  fail "crowdsec-agent is not ready"

echo "      - checking the bouncer is streaming from the LAPI"
# After a restart the plugin reconnects on its next tick (up to 60s), so wait
# for the pull instead of reading once.
stream_seen=0
for _ in $(seq 1 30); do
  lapi_logs="$("${KUBECTL[@]}" -n talos-cloud logs deploy/crowdsec-lapi --tail=2000)"
  if grep -Fq '/v1/decisions/stream' <<<"$lapi_logs"; then
    stream_seen=1
    break
  fi
  sleep 3
done
[ "$stream_seen" -eq 1 ] ||
  fail "the LAPI has not served a decision stream — the bouncer is not connected"

echo "      - checking the agent watches a Traefik log file"
agent_logs="$("${KUBECTL[@]}" -n talos-cloud logs -c crowdsec-agent ds/crowdsec-agent --tail=400)"
grep -Fq '/var/log/containers/traefik-' <<<"$agent_logs" ||
  fail "the agent is not tailing Traefik's container log"

echo "    - the edge security stack is wired and serving"
