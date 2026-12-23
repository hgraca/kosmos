#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "CROWDSEC NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the crowdsec network policy"

POLICY="src/apps/crowdsec/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "missing $POLICY"

echo "      - checking both workloads are denied by default"
grep -Fq 'k8s-app: crowdsec' "$POLICY" ||
  fail "the policies must select the chart's pods (k8s-app: crowdsec)"
grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$POLICY" ||
  fail "the default deny must cover ingress"
grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$POLICY" ||
  fail "the default deny must cover egress"

echo "      - checking the LAPI admits the bouncer and the agent on 8080"
lapi_doc="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*crowdsec-allow-lapi-from-bouncer-and-agent/ {print}' "$POLICY")"
[ -n "$lapi_doc" ] || fail "missing the LAPI ingress allowance"
grep -Fq 'type: lapi' <<<"$lapi_doc" ||
  fail "the ingress allowance must select the LAPI pod"
grep -Fq 'kubernetes.io/metadata.name: kube-system' <<<"$lapi_doc" ||
  fail "the bouncer lives in kube-system"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$lapi_doc" ||
  fail "the ingress allowance must name the Traefik pods"
grep -Fq 'app.kubernetes.io/instance: traefik-kube-system' <<<"$lapi_doc" ||
  fail "the ingress allowance must narrow to this cluster's Traefik release"
grep -Fq 'type: agent' <<<"$lapi_doc" ||
  fail "the agent must reach the LAPI to register and stream alerts"
grep -Fq 'port: 8080' <<<"$lapi_doc" ||
  fail "the LAPI listens on 8080"
# The chart probes 8080 itself, and a probe is node->pod traffic.
for cidr in TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR; do
  grep -Fq "\${$cidr}" <<<"$lapi_doc" ||
    fail "the LAPI policy must admit ${cidr} on the probe port"
done

echo "      - checking egress admits only DNS, the LAPI and https"
egress_doc="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*crowdsec-allow-egress/ {print}' "$POLICY")"
[ -n "$egress_doc" ] || fail "missing the egress allowance"
for want in 'port: 53' 'port: 8080' 'port: 443'; do
  grep -Fq "$want" <<<"$egress_doc" || fail "egress must admit $want"
done
grep -Fq 'k8s-app: kube-dns' <<<"$egress_doc" ||
  fail "DNS must be admitted or the agent cannot reach the LAPI by name"
grep -Fq 'type: lapi' <<<"$egress_doc" ||
  fail "the agent's LAPI egress must be narrowed to the LAPI pods"

echo "      - checking the agent metrics port admits only kubelet probes"
# The chart gates the agent's probes on its metrics port, so that port must be
# admitted from node addresses and from nowhere else.
probe_doc="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*crowdsec-allow-agent-probes/ {print}' "$POLICY")"
[ -n "$probe_doc" ] || fail "missing the agent probe allowance"
grep -Fq 'type: agent' <<<"$probe_doc" ||
  fail "the probe allowance must select the agent pods"
grep -Fq 'port: 6060' <<<"$probe_doc" ||
  fail "the agent probes use its metrics port 6060"
for cidr in TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR; do
  grep -Fq "\${$cidr}" <<<"$probe_doc" ||
    fail "the agent probe allowance must admit ${cidr}"
done
if sed -n '/ingress:/,$p' <<<"$probe_doc" | grep -Eq 'namespaceSelector|podSelector:'; then
  fail "no pod or namespace may reach the agent metrics port"
fi
if [ "$(grep -c 'port: 6060' "$POLICY")" -ne 1 ]; then
  fail "the metrics port must be admitted only in the probe allowance"
fi
if grep -Eq 'port: (9153|9100)' "$POLICY"; then
  fail "unrelated metrics ports must stay closed until SigNoz scrapes them"
fi

echo "      - checking no policy carries a literal cluster range"
if grep -Eq '(10\.42\.|10\.43\.|172\.31\.|198\.18\.)' "$POLICY"; then
  fail "a network policy carries a literal cluster range; use the declared variables"
fi

echo "    - crowdsec network policy is valid"
