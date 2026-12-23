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
for var in TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR; do
  if ! grep -Eq "^${var} \?= [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$" "$MAKEFILE"; then
    fail "$var must be declared in Makefile as a ?= default with a CIDR value"
  fi
done

# The issuer travels the same pipeline, and an empty substitution would reach the
# cluster as the literal `${TALOS_CLOUD_ISSUER}` — accepted by kubectl, rejected at run.
if ! grep -Eq '^TALOS_CLOUD_ISSUER \?= https://[^ ]+/realms/[^ ]+$' "$MAKEFILE"; then
  fail "TALOS_CLOUD_ISSUER must be declared in Makefile as a ?= default naming a realm"
fi
# Rendering a malformed override is how a broken host reaches the cluster.
if ! grep -Fq '$(error TALOS_CLOUD_ISSUER must be' "$MAKEFILE"; then
  fail "the Makefile must refuse a malformed issuer before rendering"
fi
# A port is not a Kubernetes host or a Traefik Host() rule, only http(s) can
# reach the provider, and the imported realm is talos-cloud.
for bad in 'https://auth.example.com:8443/realms/talos-cloud' \
    'ftp://auth.example.com/realms/talos-cloud' \
    'https://auth_example.com/realms/talos-cloud' \
    'https://Auth.talos-cloud.local/realms/talos-cloud' \
    'https://auth.example.com/a/../realms/talos-cloud' \
    'https://auth.example.com/realms/talos-cloud' \
    'https://auth.example.com/realms/other'; do
  if make -s TALOS_CLOUD_ISSUER="$bad" --eval='p: ; @:' p >/dev/null 2>&1; then
    fail "the Makefile must reject the issuer ${bad}"
  fi
done
# The mkcert wildcard and dnsmasq cover talos-cloud.local subdomains.
if ! make -s TALOS_CLOUD_ISSUER='https://login.talos-cloud.local/realms/talos-cloud' --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "a talos-cloud.local issuer host must be accepted"
fi
# A Make function in the value must be read raw and rejected, never evaluated.
pwn="$(mktemp -u "${TMPDIR:-/tmp}/talos-cloud-issuer.XXXXXX")"
if make -s "TALOS_CLOUD_ISSUER=\$(shell touch ${pwn})/realms/talos-cloud" --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the Makefile must reject an issuer carrying a Make function"
fi
if [ -e "$pwn" ]; then
  rm -f "$pwn"
  fail "the Makefile must not evaluate a function embedded in the issuer"
fi

echo "      - checking the manifest pipeline passes all of them to envsubst"
for var in TALOS_CLOUD_PROJECT_ROOT TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR TALOS_CLOUD_ISSUER TALOS_CLOUD_ISSUER_REALM TALOS_CLOUD_ISSUER_ORIGIN TALOS_CLOUD_ISSUER_HOST TALOS_CLOUD_ISSUER_PREFIX TALOS_CLOUD_ISSUER_HTTP_PATH PLATFORM_NAME PLATFORM_DOMAIN PLATFORM_DOMAIN_RE TALOS_CLOUD_NAMESPACE; do
  if ! grep -Fq "\$\$${var}" "$MAKEFILE"; then
    fail "envsubst's name list must name $var — a Make variable is not in the child's environment otherwise"
  fi
  if ! grep -Fq "${var}=\"\$(${var})\"" "$MAKEFILE"; then
    fail "$var must be passed inline to the manifest pipeline, or it expands to nothing"
  fi
done

echo "      - checking the edge range contains the k3d subnet"
subnet="$(grep -E '^K3D_SUBNET \?= ' "$MAKEFILE" | head -1 | sed 's/.*= //')"
edge="$(grep -E '^TALOS_CLOUD_EDGE_CIDR \?= ' "$MAKEFILE" | head -1 | sed 's/.*= //')"
[ -n "$subnet" ] || fail "K3D_SUBNET must be declared"
[ -n "$edge" ] || fail "TALOS_CLOUD_EDGE_CIDR must be declared"
if ! python3 - "$subnet" "$edge" <<'PY'
import ipaddress, sys
subnet, edge = (ipaddress.ip_network(value) for value in sys.argv[1:3])
sys.exit(0 if subnet.subnet_of(edge) else 1)
PY
then
  fail "K3D_SUBNET ($subnet) must sit inside TALOS_CLOUD_EDGE_CIDR ($edge)"
fi

echo "      - checking the rendered policy has no empty or unexpanded range"
rendered="$(
  TALOS_CLOUD_PROJECT_ROOT="$PWD" \
  TALOS_CLOUD_CLUSTER_CIDR="10.42.0.0/16" \
  TALOS_CLOUD_SERVICE_CIDR="10.43.0.0/16" \
  TALOS_CLOUD_NODE_CIDR="172.31.0.0/16" \
  TALOS_CLOUD_EDGE_CIDR="198.18.0.0/15" \
  TALOS_CLOUD_NAMESPACE="talos-cloud" \
  PLATFORM_NAME="talos-cloud" \
  PLATFORM_DOMAIN="talos-cloud.local" \
  envsubst '$TALOS_CLOUD_PROJECT_ROOT $TALOS_CLOUD_CLUSTER_CIDR $TALOS_CLOUD_SERVICE_CIDR $TALOS_CLOUD_NODE_CIDR $TALOS_CLOUD_EDGE_CIDR $TALOS_CLOUD_NAMESPACE $PLATFORM_NAME $PLATFORM_DOMAIN' < "$POLICY"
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
