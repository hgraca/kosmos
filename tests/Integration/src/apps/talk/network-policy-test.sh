#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TALK NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the talk network policies"

POLICY="src/apps/talk/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "missing $POLICY"

policy_doc() {
  awk -v name="$1" '$0 ~ "name: " name "$" { f = 1 } f && /^---/ { exit } f' "$POLICY"
}

echo "      - checking both pods are denied by default"
for name in talk-default-deny talk-turn-default-deny; do
  doc="$(policy_doc "$name")"
  [ -n "$doc" ] || fail "the policy must carry $name"
  grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' <<<"$doc" ||
    fail "$name must cover ingress"
  grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' <<<"$doc" ||
    fail "$name must cover egress"
done
grep -Fq 'app.kubernetes.io/name: talk' <<<"$(policy_doc talk-default-deny)" ||
  fail "the default deny must select the talk pods"
grep -Fq 'app.kubernetes.io/name: talk-turn' <<<"$(policy_doc talk-turn-default-deny)" ||
  fail "the default deny must select the TURN pod"

echo "      - checking the signaling server is reached through the ingress and calls the drive"
ingress_doc="$(policy_doc talk-allow-http-from-ingress)"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$ingress_doc" ||
  fail "Traefik is the only legitimate browser-facing source"
grep -Fq 'port: 8081' <<<"$ingress_doc" ||
  fail "browsers and the drive reach the signaling server on its 8081"
grep -Fq 'cidr: ${TALOS_CLOUD_NODE_CIDR}' <<<"$ingress_doc" ||
  fail "the kubelet probes from the node network and must be admitted on 8081"
egress_doc="$(policy_doc talk-allow-runtime-dependencies-egress)"
traefik_peer="$(sed -n '/app.kubernetes.io\/name: traefik/,/^    - to:/p' <<<"$egress_doc")"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$egress_doc" ||
  fail "egress must admit the ingress that fronts Nextcloud"
grep -Fq 'port: 443' <<<"$traefik_peer" || fail "egress must admit HTTPS through Traefik"
grep -Fq 'port: 53' <<<"$egress_doc" || fail "the backend resolves cloud.talos-cloud.local by name"

echo "      - checking the TURN ingress admits the edge range only on the TURN ports"
turn_doc="$(policy_doc talk-turn-allow-turn-ingress)"
grep -Fq 'app.kubernetes.io/name: talk-turn' <<<"$turn_doc" ||
  fail "the TURN rule must select the coturn pod"
grep -Fq 'ipBlock:' <<<"$turn_doc" || fail "TURN traffic arrives from the edge network, not a namespace"
grep -Fq 'cidr: ${TALOS_CLOUD_EDGE_CIDR}' <<<"$turn_doc" ||
  fail "the TURN ingress must admit the declared edge range"
grep -Fq 'cidr: ${TALOS_CLOUD_NODE_CIDR}' <<<"$turn_doc" &&
  grep -Fq 'cidr: ${TALOS_CLOUD_CLUSTER_CIDR}' <<<"$turn_doc" ||
  fail "the TURN ingress must admit node and cluster SNATed sources"
grep -Fq 'port: 3478' <<<"$turn_doc" || fail "the TURN ingress must open the listening port"
for port in $(seq 49160 49191); do
  grep -Fq "port: $port" <<<"$turn_doc" ||
    fail "the TURN ingress must open relay port $port"
done
if grep -Fq 'protocol: TCP' <<<"$turn_doc"; then
  fail "TURN is advertised over UDP only, so the ingress must not open a TCP port"
fi
if grep -Eq '^[[:space:]]*-[[:space:]]*namespaceSelector:' <<<"$turn_doc"; then
  fail "the TURN ingress must not admit a namespace"
fi

echo "      - checking the SFU's media path to coturn is admitted"
media_ingress="$(policy_doc talk-allow-media-from-turn)"
[ -n "$media_ingress" ] || fail "the policy must admit coturn's relayed media into the backend"
grep -Fq 'app.kubernetes.io/name: talk' <<<"$media_ingress" &&
  grep -Fq 'app.kubernetes.io/name: talk-turn' <<<"$media_ingress" ||
  fail "coturn's media ingress must select the backend and admit the TURN pod"
grep -Fq 'app.kubernetes.io/name: talk-turn' <<<"$egress_doc" ||
  fail "talk egress must admit the TURN service for Janus's relay allocation"
turn_egress="$(sed -n '/app.kubernetes.io\/name: talk-turn/,/^---/p' <<<"$egress_doc")"
grep -Fq 'port: 3478' <<<"$turn_egress" || fail "talk egress must admit the TURN port"
grep -Fq 'protocol: UDP' <<<"$turn_egress" ||
  fail "talk egress must admit TURN over UDP"
if grep -Fq 'protocol: TCP' <<<"$turn_egress"; then
  fail "talk egress must not admit a TCP TURN port"
fi
janus_ingress="$(policy_doc talk-turn-allow-janus-turn)"
[ -n "$janus_ingress" ] || fail "the policy must admit Janus's TURN allocation"
grep -Fq 'app.kubernetes.io/name: talk' <<<"$janus_ingress" ||
  fail "the TURN pod must admit the backend pod"
grep -Fq 'port: 3478' <<<"$janus_ingress" || fail "Janus reaches TURN on 3478"
if grep -Fq 'protocol: TCP' <<<"$janus_ingress"; then
  fail "Janus's TURN allocation is UDP-only"
fi
if grep -Eq '^[[:space:]]*-[[:space:]]*namespaceSelector:' <<<"$janus_ingress"; then
  fail "Janus's TURN ingress must not admit a namespace"
fi
relay_egress="$(policy_doc talk-turn-allow-relay-egress)"
[ -n "$relay_egress" ] || fail "coturn must be allowed to relay to its peers"
grep -Fq 'protocol: UDP' <<<"$relay_egress" ||
  fail "coturn relays media over UDP to whatever peer address a client advertises"

echo "      - checking no peer is a bare namespace"
if awk '
  function close_item() { if (item && ns && !ps) bad = 1; item = 0; ns = 0; ps = 0 }
  function close_peer() { close_item(); open = 0 }
  /^---/ { close_peer(); next }
  /^[[:space:]]+-[[:space:]]*(to|from):/ { close_peer(); open = 1; next }
  open && /^[[:space:]]+-[[:space:]]*namespaceSelector:/ { close_item(); item = 1; ns = 1; next }
  open && /^[[:space:]]+-[[:space:]]*(podSelector|ipBlock):/ { close_item(); item = 1; next }
  open && item && /^[[:space:]]+podSelector:/ { ps = 1; next }
  END { close_peer(); exit bad ? 0 : 1 }
' "$POLICY"; then
  fail "every namespace peer must be narrowed by a podSelector"
fi

echo "    - the talk network policies are valid"
