#!/usr/bin/env bash
# requires-cluster: probes the live argocd egress fence and the rollout Jobs
# The manifest test says what the policies should do; only a running cluster
# shows whether the CNI enforces them, whether the DNS filter resolves cluster
# names while refusing external ones, and whether the rollout Jobs converged.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
  echo "ARGOCD EGRESS RUNTIME TEST FAILED: $1" >&2
  exit 1
}

KUBECTL=(kubectl --kubeconfig ".kube/config")
ARGOCD=argocd
PLATFORM=talos-cloud
FILTER_IP=10.43.254.53

FILTER_PROBE="egress-filter-probe-$$"
PLAIN_PROBE="egress-plain-probe-$$"

cleanup() {
  for pod in "$FILTER_PROBE" "$PLAIN_PROBE"; do
    "${KUBECTL[@]}" -n "$ARGOCD" delete pod "$pod" --ignore-not-found \
      --wait=false >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

probe_exec() { # <pod> <command…>
  local pod="$1"
  shift
  "${KUBECTL[@]}" -n "$ARGOCD" exec "$pod" -- "$@" 2>&1
}

# The CNI programs a new pod's address into the NetworkPolicy sets a moment
# after the pod starts, so a first probe can be refused by the default-deny
# before the allow rule applies. Waiting for one allowed query proves the sets
# converged before any refusal below is treated as evidence.
wait_probe() { # <pod> <command…>
  local pod="$1" attempt
  shift
  for attempt in $(seq 1 30); do
    if "${KUBECTL[@]}" -n "$ARGOCD" exec "$pod" -- "$@" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  fail "the probe in $pod never converged on: $*"
}

wait_probe_pod() { # <pod>
  local pod="$1" attempt phase
  for attempt in $(seq 1 60); do
    phase="$("${KUBECTL[@]}" -n "$ARGOCD" get pod "$pod" \
      -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    [ "$phase" = "Running" ] && return 0
    sleep 1
  done
  fail "probe pod $pod never started (phase='${phase}')"
}

echo "    - probing the running argocd egress fence"

echo "      - checking the DNS filter is deployed at the reserved address"
"${KUBECTL[@]}" -n "$ARGOCD" get deployment argocd-dns-filter >/dev/null 2>&1 ||
  fail "the argocd-dns-filter Deployment is not deployed"
service_ip="$("${KUBECTL[@]}" -n "$ARGOCD" get service argocd-dns-filter \
  -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)"
[ "$service_ip" = "$FILTER_IP" ] ||
  fail "the DNS filter Service must keep the reserved address the pods query, got '${service_ip}'"
for dep in argo-cd-repo-server argo-cd-applicationset-controller; do
  policy="$("${KUBECTL[@]}" -n "$ARGOCD" get deployment "$dep" \
    -o jsonpath='{.spec.template.spec.dnsPolicy}' 2>/dev/null || true)"
  [ "$policy" = "None" ] || fail "$dep must drop ClusterFirst to use the filter (dnsPolicy='${policy}')"
  nameserver="$("${KUBECTL[@]}" -n "$ARGOCD" get deployment "$dep" \
    -o jsonpath='{.spec.template.spec.dnsConfig.nameservers[0]}' 2>/dev/null || true)"
  [ "$nameserver" = "$FILTER_IP" ] ||
    fail "$dep must query the DNS filter, got '${nameserver}'"
done

filter_pod_ip="$("${KUBECTL[@]}" -n "$ARGOCD" get pod \
  -l app.kubernetes.io/component=dns-filter \
  -o jsonpath='{.items[0].status.podIP}' 2>/dev/null || true)"
[ -n "$filter_pod_ip" ] || fail "the DNS filter pod has no address"

"${KUBECTL[@]}" -n "$ARGOCD" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${FILTER_PROBE}
  labels:
    app.kubernetes.io/name: argocd-repo-server
spec:
  restartPolicy: Never
  dnsPolicy: None
  dnsConfig:
    nameservers:
      - ${FILTER_IP}
    searches:
      - argocd.svc.cluster.local
      - svc.cluster.local
      - cluster.local
  securityContext:
    runAsNonRoot: true
    runAsUser: 65534
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: probe
      image: ${PROBE_IMAGE}
      command: ["sleep", "600"]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
---
apiVersion: v1
kind: Pod
metadata:
  name: ${PLAIN_PROBE}
spec:
  restartPolicy: Never
  securityContext:
    runAsNonRoot: true
    runAsUser: 65534
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: probe
      image: ${PROBE_IMAGE}
      command: ["sleep", "600"]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
EOF
wait_probe_pod "$FILTER_PROBE"
wait_probe_pod "$PLAIN_PROBE"

echo "      - checking a repo-server pod resolves cluster names through the filter"
wait_probe "$FILTER_PROBE" nslookup argo-cd-repo-server.argocd.svc.cluster.local
out="$(probe_exec "$FILTER_PROBE" nslookup argo-cd-repo-server.argocd.svc.cluster.local)" || true
grep -Fq 'Name:' <<<"$out" && grep -Fq 'Address:' <<<"$out" ||
  fail "a repo-server pod cannot resolve cluster names through the DNS filter: ${out}"

echo "      - checking the filter refuses every external name"
rc=0
out="$(probe_exec "$FILTER_PROBE" nslookup github.com)" || rc=$?
[ "$rc" -ne 0 ] && grep -Fq 'NXDOMAIN' <<<"$out" ||
  fail "the DNS filter must answer external names NXDOMAIN, got (exit $rc): ${out}"

echo "      - checking the cluster resolver still resolves external names (control)"
wait_probe "$PLAIN_PROBE" nslookup github.com
rc=0
out="$(probe_exec "$PLAIN_PROBE" nslookup github.com)" || rc=$?
[ "$rc" -eq 0 ] ||
  fail "a pod outside the fence should still resolve externally through cluster DNS: ${out}"

echo "      - checking a repo-server pod may not query the cluster resolver"
rc=0
out="$(probe_exec "$FILTER_PROBE" nslookup github.com 10.43.0.10)" || rc=$?
[ "$rc" -ne 0 ] || fail "a repo-server pod reached the cluster DNS directly: ${out}"

echo "      - checking a pod outside the fence cannot query the DNS filter"
rc=0
out="$(probe_exec "$PLAIN_PROBE" nslookup github.com "$filter_pod_ip")" || rc=$?
[ "$rc" -ne 0 ] && ! grep -Fq 'Name:' <<<"$out" ||
  fail "an unlabelled pod reached the DNS filter — the port 53 fence is not in force: ${out}"

echo "      - checking the egress proxy answers repo-server pods and only them"
out="$(probe_exec "$FILTER_PROBE" \
  wget -T 3 -O /dev/null http://argocd-egress-proxy.argocd.svc.cluster.local:3128/)" || true
grep -Fq 'HTTP/' <<<"$out" ||
  fail "a repo-server pod cannot reach the egress proxy on 3128: ${out}"
out="$(probe_exec "$PLAIN_PROBE" \
  wget -T 3 -O /dev/null http://argocd-egress-proxy.argocd.svc.cluster.local:3128/)" || true
if grep -Fq 'HTTP/' <<<"$out"; then
  fail "the egress proxy answers a pod that is not a repo-server or applicationset-controller: ${out}"
fi

echo "      - checking the rollout Jobs and CronJob converged"
succeeded="$("${KUBECTL[@]}" -n "$PLATFORM" get job keycloak-bootstrap \
  -o jsonpath='{.status.succeeded}' 2>/dev/null || true)"
[ "$succeeded" = "1" ] ||
  fail "the keycloak-bootstrap PostSync Job has not succeeded (succeeded='${succeeded}')"

want_hash="$("${KUBECTL[@]}" -n "$PLATFORM" get secret sites-core-db -o json 2>/dev/null |
  jq -S -c '.data // {}' | sha256sum | cut -c1-16)"
got_hash="$("${KUBECTL[@]}" -n "$PLATFORM" get deployment sites \
  -o jsonpath='{.spec.template.metadata.annotations.talos-cloud-sites-core-db-hash}' 2>/dev/null || true)"
[ -n "$want_hash" ] && [ "$got_hash" = "$want_hash" ] ||
  fail "the sites secret-roll Job did not converge the Portal Deployment (have '${got_hash}', want '${want_hash}')"

last_success="$("${KUBECTL[@]}" -n "$PLATFORM" get cronjob maps-routing-graph-roll \
  -o jsonpath='{.status.lastSuccessfulTime}' 2>/dev/null || true)"
[ -n "$last_success" ] ||
  fail "the maps-routing graph-roll CronJob has not completed a run"

echo "    - the argocd egress fence and the rollout Jobs hold at runtime"
