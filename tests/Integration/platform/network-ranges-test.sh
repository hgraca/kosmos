#!/usr/bin/env bash
# The cluster's address ranges, named once. A NetworkPolicy has to state them, and
# a k3s or k3d change moves them without touching any manifest that hardcodes one.

set -euo pipefail

fail() {
  echo "NETWORK RANGES TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the cluster range declarations"

MAKEFILE="Makefile"
POLICY="src/apps/traefik/k8s/network-policy.yaml"

for f in "$MAKEFILE" "$POLICY"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking each range is declared once, with a default"
for var in KOSMOS_CLUSTER_CIDR KOSMOS_SERVICE_CIDR KOSMOS_NODE_CIDR KOSMOS_EDGE_CIDR; do
  if ! grep -Eq "^${var} \?= [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$" "$MAKEFILE"; then
    fail "$var must be declared in Makefile as a ?= default with a CIDR value"
  fi
done

# The issuer travels the same pipeline, and an empty substitution would reach the
# cluster as the literal `${KOSMOS_ISSUER}` — accepted by kubectl, rejected at run.
if ! grep -Eq '^KOSMOS_ISSUER \?= https://[^ ]+/realms/[^ ]+$' "$MAKEFILE"; then
  fail "KOSMOS_ISSUER must be declared in Makefile as a ?= default naming a realm"
fi
# Rendering a malformed override is how a broken host reaches the cluster.
if ! grep -Fq '$(error KOSMOS_ISSUER must be' "$MAKEFILE"; then
  fail "the Makefile must refuse a malformed issuer before rendering"
fi
# A port is not a Kubernetes host or a Traefik Host() rule, only http(s) can
# reach the provider, and the imported realm is kosmos.
for bad in 'https://auth.example.com:8443/realms/kosmos' \
    'ftp://auth.example.com/realms/kosmos' \
    'https://auth_example.com/realms/kosmos' \
    'https://Auth.kosmos.local/realms/kosmos' \
    'https://auth.example.com/a/../realms/kosmos' \
    'https://auth.example.com/realms/kosmos' \
    'https://auth.example.com/realms/other'; do
  if make -s KOSMOS_ISSUER="$bad" --eval='p: ; @:' p >/dev/null 2>&1; then
    fail "the Makefile must reject the issuer ${bad}"
  fi
done
# The mkcert wildcard and dnsmasq cover kosmos.local subdomains.
if ! make -s KOSMOS_ISSUER='https://login.kosmos.local/realms/kosmos' --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "a kosmos.local issuer host must be accepted"
fi
# A Make function in the value must be read raw and rejected, never evaluated.
pwn="$(mktemp -u "${TMPDIR:-/tmp}/kosmos-issuer.XXXXXX")"
if make -s "KOSMOS_ISSUER=\$(shell touch ${pwn})/realms/kosmos" --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the Makefile must reject an issuer carrying a Make function"
fi
if [ -e "$pwn" ]; then
  rm -f "$pwn"
  fail "the Makefile must not evaluate a function embedded in the issuer"
fi

echo "      - checking the manifest pipeline passes all of them to envsubst"
for var in KOSMOS_PROJECT_ROOT KOSMOS_CLUSTER_CIDR KOSMOS_SERVICE_CIDR KOSMOS_NODE_CIDR KOSMOS_EDGE_CIDR KOSMOS_ISSUER KOSMOS_ISSUER_REALM KOSMOS_ISSUER_ORIGIN KOSMOS_ISSUER_HOST KOSMOS_ISSUER_PREFIX KOSMOS_ISSUER_HTTP_PATH; do
  if ! grep -Fq "\$\$${var}" "$MAKEFILE"; then
    fail "envsubst's name list must name $var — a Make variable is not in the child's environment otherwise"
  fi
  if ! grep -Fq "${var}=\"\$(${var})\"" "$MAKEFILE"; then
    fail "$var must be passed inline to the manifest pipeline, or it expands to nothing"
  fi
done

echo "      - checking the edge range contains the k3d subnet"
subnet="$(grep -E '^K3D_SUBNET \?= ' "$MAKEFILE" | head -1 | sed 's/.*= //')"
edge="$(grep -E '^KOSMOS_EDGE_CIDR \?= ' "$MAKEFILE" | head -1 | sed 's/.*= //')"
[ -n "$subnet" ] || fail "K3D_SUBNET must be declared"
[ -n "$edge" ] || fail "KOSMOS_EDGE_CIDR must be declared"
if ! python3 - "$subnet" "$edge" <<'PY'
import ipaddress, sys
subnet, edge = (ipaddress.ip_network(value) for value in sys.argv[1:3])
sys.exit(0 if subnet.subnet_of(edge) else 1)
PY
then
  fail "K3D_SUBNET ($subnet) must sit inside KOSMOS_EDGE_CIDR ($edge)"
fi

echo "      - checking the rendered policy has no empty or unexpanded range"
rendered="$(
  KOSMOS_PROJECT_ROOT="$PWD" \
  KOSMOS_CLUSTER_CIDR="10.42.0.0/16" \
  KOSMOS_SERVICE_CIDR="10.43.0.0/16" \
  KOSMOS_NODE_CIDR="172.31.0.0/16" \
  KOSMOS_EDGE_CIDR="198.18.0.0/15" \
  KOSMOS_NAMESPACE="kosmos" \
  PLATFORM_NAME="kosmos" \
  PLATFORM_DOMAIN="kosmos.local" \
  envsubst '$KOSMOS_PROJECT_ROOT $KOSMOS_CLUSTER_CIDR $KOSMOS_SERVICE_CIDR $KOSMOS_NODE_CIDR $KOSMOS_EDGE_CIDR $KOSMOS_NAMESPACE $PLATFORM_NAME $PLATFORM_DOMAIN' < "$POLICY"
)"
if grep -Fq 'cidr: ""' <<<"$rendered"; then
  fail "a range expanded to nothing — the variable is not reaching envsubst"
fi
if grep -Fq '$' <<<"$rendered"; then
  fail "a placeholder survived rendering; the API server would reject the manifest"
fi

echo "      - checking no policy carries a literal range"
# Every policy this story creates or edits states its ranges as variables; a
# literal is a copy that drifts when k3d or k3s moves the cluster.
if grep -rEn '(10\.42\.|10\.43\.|172\.31\.|198\.18\.)' \
  --include='network-policy*.yaml' src/apps/ >/dev/null 2>&1; then
  grep -rEn '(10\.42\.|10\.43\.|172\.31\.|198\.18\.)' \
    --include='network-policy*.yaml' src/apps/ >&2
  fail "a network policy carries a literal cluster range; use the declared variables"
fi

echo "    - cluster range declarations are valid"
