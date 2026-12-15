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
grep -Fq 'namespace: kosmos' <<<"$blocklist" ||
  fail "security-blocklist must live in kosmos — Traefik resolves a middleware only in its route's namespace"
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

echo "    - edge security middlewares are valid"
