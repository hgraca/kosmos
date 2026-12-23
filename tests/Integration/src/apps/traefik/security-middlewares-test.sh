#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TRAEFIK SECURITY MIDDLEWARES TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the edge security middlewares"

MIDDLEWARES="src/apps/traefik/k8s/security-middlewares.yaml"
[ -f "$MIDDLEWARES" ] ||
  fail "Missing $MIDDLEWARES — the blocklist has no manifest"

echo "      - checking the blocklist denies curated ranges"
blocklist="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*security-blocklist/ {print}' "$MIDDLEWARES")"
[ -n "$blocklist" ] || fail "security-blocklist middleware is missing"
grep -Fq 'namespace: ${TALOS_CLOUD_NAMESPACE}' <<<"$blocklist" ||
  fail "security-blocklist must live in the platform namespace — Traefik resolves a middleware only in its route's namespace"
grep -Fq 'ipDenyList:' <<<"$blocklist" ||
  fail "security-blocklist must carry an ipDenyList — Traefik has no built-in deny list"
grep -Fq 'plugin:' <<<"$blocklist" ||
  fail "security-blocklist must use the denyip plugin, which is what enforces the list"
entries="$(sed -n '/ipDenyList:/,/^[a-z]/p' <<<"$blocklist" | grep -Ec '^[[:space:]]+-[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+')"
[ "$entries" -ge 1 ] ||
  fail "security-blocklist has no ipDenyList entries — a deny list that denies nothing is not a control"

echo "      - checking the blocklist never names a cluster range"
for bad in '10.0.0.0/8' '10.42.' '10.43.' '172.16.' '172.31.' '192.168.' '198.18.'; do
  if grep -Fq -- "$bad" <<<"$blocklist"; then
    fail "security-blocklist must never contain $bad — it would cut the cluster or the edge out"
  fi
done

echo "      - checking the reputation filter downloads public lists safely"
reputation="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*security-reputation/ {print}' "$MIDDLEWARES")"
[ -n "$reputation" ] || fail "security-reputation middleware is missing"
grep -Fq 'namespace: ${TALOS_CLOUD_NAMESPACE}' <<<"$reputation" ||
  fail "security-reputation must live in talos-cloud, like the other edge middlewares"
grep -Fq 'threatdb:' <<<"$reputation" ||
  fail "security-reputation must use the threatdb plugin"
grep -Fq 'url: https://raw.githubusercontent.com/firehol/blocklist-ipsets/master/firehol_level1.netset' <<<"$reputation" ||
  fail "the reputation filter needs at least one public list url"
grep -Eq 'minEntries:[[:space:]]*[1-9]' <<<"$reputation" ||
  fail "minEntries guards against a truncated or error page replacing the list"
grep -Eq 'excludePrivateIPs:[[:space:]]*true' <<<"$reputation" ||
  fail "private addresses must bypass the lists"
grep -Eq 'failClosed:[[:space:]]*false' <<<"$reputation" ||
  fail "an unreachable feed must fail open, not take the platform down"
for var in TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR; do
  grep -Fq "\${$var}" <<<"$reputation" ||
    fail "the reputation filter must allow $var so internal traffic is never blocked"
done
if grep -Fq 'statusPath' <<<"$reputation"; then
  fail "statusPath would open an unauthenticated endpoint with no consumer"
fi

echo "      - checking the CrowdSec bouncer rides the stream from the LAPI"
crowdsec="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*security-crowdsec/ {print}' "$MIDDLEWARES")"
[ -n "$crowdsec" ] || fail "security-crowdsec middleware is missing"
grep -Fq 'namespace: ${TALOS_CLOUD_NAMESPACE}' <<<"$crowdsec" ||
  fail "security-crowdsec must live in talos-cloud, like the other edge middlewares"
grep -Fq 'crowdsecMode: stream' <<<"$crowdsec" ||
  fail "stream mode keeps the request path off the LAPI"
grep -Eq 'updateMaxFailure:[[:space:]]*-1' <<<"$crowdsec" ||
  fail "updateMaxFailure must be -1: the default (0) fails closed on the first failed refresh"
grep -Eq 'streamStartupBlock:[[:space:]]*false' <<<"$crowdsec" ||
  fail "streamStartupBlock must be false: the edge must start while the LAPI is down"
grep -Fq 'crowdsecLapiScheme: http' <<<"$crowdsec" ||
  fail "the in-cluster LAPI speaks plain http"
grep -Fq 'crowdsecLapiHost: crowdsec-service.${TALOS_CLOUD_NAMESPACE}.svc.cluster.local:8080' <<<"$crowdsec" ||
  fail "the bouncer must reach the LAPI Service in talos-cloud on 8080"
grep -Fq 'crowdsecLapiPath: /' <<<"$crowdsec" ||
  fail "the LAPI is served at the root path"
grep -Fq 'crowdsecLapiKeyFile: /etc/traefik/crowdsec/BOUNCER_KEY_traefik' <<<"$crowdsec" ||
  fail "the bouncer key must come from the mounted secret file"
if grep -Eq 'crowdsecLapiKey:' <<<"$crowdsec"; then
  fail "the bouncer key must never be inlined in the middleware"
fi
for var in TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR; do
  grep -Fq "\${$var}" <<<"$crowdsec" ||
    fail "the bouncer must trust $var so internal traffic is never banned"
done
if grep -Fq 'crowdsecAppsecEnabled' <<<"$crowdsec"; then
  fail "AppSec is deferred: the bouncer must not enable it"
fi

echo "    - edge security middlewares are valid"
