#!/usr/bin/env bash
# The ingress controller's API and dashboard listen on 8080 with no
# authentication. Nothing selected the pod, so every namespace could reach them.

set -euo pipefail

fail() {
  echo "TRAEFIK NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the traefik ingress fence"

POLICY="src/apps/traefik/k8s/network-policy.yaml"
if [ ! -f "$POLICY" ]; then
  fail "Missing $POLICY — the API on 8080 is reachable from every pod without it"
fi

content="$(cat "$POLICY")"

echo "      - checking it selects the ingress controller"
for label in 'app.kubernetes.io/name: traefik' 'app.kubernetes.io/instance: traefik-kube-system'; do
  if ! grep -Fq "$label" <<<"$content"; then
    fail "the policy must select the controller by $label"
  fi
done
if ! grep -A4 'podSelector:' <<<"$content" | grep -Fq 'matchLabels:'; then
  fail "the policy must select by labels, not by an empty selector"
fi
if ! grep -Fq 'policyTypes:' <<<"$content"; then
  fail "the policy must declare its policyTypes"
fi

echo "      - checking ingress alone is policed"
# Egress is deliberately open: Traefik proxies to Services in three namespaces and
# to the API server, and an egress list is a second place to forget a route.
if grep -A3 'policyTypes:' <<<"$content" | grep -Fq 'Egress'; then
  fail "egress must stay unpoliced — see the comment at the top of the policy"
fi

echo "      - checking the public entrypoints stay open"
for port in 8000 8443; do
  if ! grep -Fq "port: $port" <<<"$content"; then
    fail "the public entrypoint on $port must remain reachable"
  fi
done
# A rule with no `from` admits everyone, which is the only honest expression of a
# load-balancer path whose source is either a client or the node.
if ! grep -Eq '^[[:space:]]+- ports:' <<<"$content"; then
  fail "the public entrypoint rule must carry no selector: its source is a client or a node address"
fi

echo "      - checking the API is reachable only by the proxies that front it"
if ! grep -B12 'port: 8080' <<<"$content" | grep -Fq 'kubernetes.io/metadata.name: ${TALOS_CLOUD_NAMESPACE}'; then
  fail "the 8080 rule must select the talos-cloud namespace — the right labels on the wrong namespace allow nothing"
fi
for proxy in 'oauth2-proxy' 'oauth2-proxy-traefik'; do
  if ! grep -Fq -- "$proxy" <<<"$content"; then
    fail "the 8080 rule must admit $proxy"
  fi
done
if ! grep -Fq 'operator: In' <<<"$content"; then
  fail "the 8080 rule must match the two proxy labels with an In expression"
fi

echo "      - checking the probes reach the port they probe"
# The chart probes 8080 itself, so the node ranges have to be admitted on it or
# Traefik never becomes ready.
if ! grep -Fq '${TALOS_CLOUD_NODE_CIDR}' <<<"$content"; then
  fail "the node range must be admitted on the probe port"
fi
if ! grep -Fq '${TALOS_CLOUD_EDGE_CIDR}' <<<"$content"; then
  fail "the k3d container range must be admitted on the probe port"
fi

echo "      - checking the metrics port is not opened"
# Nothing scrapes it until SigNoz lands, and an unused door is still a door.
if grep -Eq 'port: (8082|9100)' <<<"$content"; then
  fail "the metrics port must stay closed: nothing scrapes it yet"
fi

echo "    - traefik ingress fence is valid"
