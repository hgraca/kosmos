#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WHITEBOARD NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the whiteboard network policy"

POLICY="src/apps/whiteboard/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "missing $POLICY"

echo "      - checking the pod is denied by default"
grep -Fq 'app.kubernetes.io/name: whiteboard' "$POLICY" ||
  fail "the policies must select the whiteboard pods"
grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$POLICY" ||
  fail "the default deny must cover ingress"
grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$POLICY" ||
  fail "the default deny must cover egress"

policy_doc() {
  awk -v name="$1" '$0 ~ "name: " name "$" { f = 1 } f && /^---/ { exit } f' "$POLICY"
}

echo "      - checking browsers reach it only through the ingress controller"
ingress_doc="$(policy_doc whiteboard-allow-http-from-ingress)"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$ingress_doc" ||
  fail "Traefik is the only legitimate browser-facing source"
grep -Fq 'port: 3002' <<<"$ingress_doc" ||
  fail "the browser opens the websocket through Traefik on the server's 3002"
grep -Fq 'cidr: ${TALOS_CLOUD_NODE_CIDR}' <<<"$ingress_doc" ||
  fail "the kubelet probes from the node network and must be admitted on 3002"

echo "      - checking the server reaches Nextcloud through the ingress and resolves names"
egress_doc="$(policy_doc whiteboard-allow-runtime-dependencies-egress)"
traefik_peer="$(sed -n '/app.kubernetes.io\/name: traefik/,/^    - to:/p' <<<"$egress_doc")"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$egress_doc" ||
  fail "egress must admit the ingress that fronts Nextcloud"
grep -Fq 'port: 443' <<<"$traefik_peer" || fail "egress must admit HTTPS through Traefik"
grep -Fq 'port: 53' <<<"$egress_doc" || fail "the server resolves cloud.talos-cloud.local by name"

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

echo "    - the whiteboard network policy is valid"
