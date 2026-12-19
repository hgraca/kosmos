#!/usr/bin/env bash
# When K3D_LAN_HOST is set, the ingress is published on that address as well as on
# the loopback alias, so LAN and tailnet devices can reach the platform.

set -euo pipefail

fail() {
  echo "LAN PUBLISH TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the LAN ingress publish host"

MAKEFILE="Makefile"
[ -f "$MAKEFILE" ] || fail "missing $MAKEFILE"

if ! grep -Eq '^K3D_LAN_HOST \?=' "$MAKEFILE"; then
  fail "K3D_LAN_HOST must be declared in the Makefile as a ?= default"
fi

for port in 80 443; do
  if ! grep -Fq -- "--port \"\$(K3D_LAN_HOST):${port}:${port}@loadbalancer\"" "$MAKEFILE"; then
    fail "k3d cluster create must publish ${port} on K3D_LAN_HOST when it is set"
  fi
  if ! grep -Fq -- "--port-add \"\$(K3D_LAN_HOST):${port}:${port}@loadbalancer\"" "$MAKEFILE"; then
    fail "make up must backfill ${port} on K3D_LAN_HOST for an existing cluster"
  fi
done

# The mappings stay behind their guards, or the default run passes an empty host.
if ! grep -Fq -- '$(if $(filter-out $(K3D_API_HOST),$(K3D_LAN_HOST)),--port "$(K3D_LAN_HOST):80:80@loadbalancer"' "$MAKEFILE"; then
  fail "the LAN mappings must sit behind the K3D_LAN_HOST guard"
fi
if ! grep -Fq -- 'if [ -n "$(K3D_LAN_HOST)" ] && [ "$(K3D_LAN_HOST)" != "$(K3D_API_HOST)" ]; then' "$MAKEFILE"; then
  fail "the existing-cluster backfill must be guarded on a distinct K3D_LAN_HOST"
fi

# The control-plane API stays on the loopback alias, never on the LAN host.
if ! grep -Fq -- '--api-port "$(K3D_API_HOST):$(K3D_API_PORT)"' "$MAKEFILE"; then
  fail "the k3d API must be published on K3D_API_HOST"
fi
if grep -Fq -- '--api-port "$(K3D_LAN_HOST)' "$MAKEFILE"; then
  fail "the k3d API must stay on K3D_API_HOST"
fi

# The mappings expand from one variable, so they are rendered without running a
# recipe: `make -n` still runs the lines that invoke $(MAKE), which need a cluster.
if ! grep -Fq -- '$(K3D_LAN_PORT_MAPS) \' "$MAKEFILE"; then
  fail "k3d cluster create must publish the K3D_LAN_PORT_MAPS mappings"
fi
lan_maps() {
  make -s --eval="print-lan-maps: ; @printf '%s\n' '\$(K3D_LAN_PORT_MAPS)'" print-lan-maps "$@"
}

echo "      - expanding the LAN port mappings with and without a LAN host"

with_lan="$(lan_maps K3D_API_HOST=127.0.0.2 K3D_API_PORT=6443 K3D_LAN_HOST=192.168.68.131)"
for port in 80 443; do
  grep -Fq -- "--port \"192.168.68.131:${port}:${port}@loadbalancer\"" <<<"$with_lan" ||
    fail "the LAN host must map port ${port}: $with_lan"
done
if grep -Fq -- '127.0.0.2' <<<"$with_lan"; then
  fail "the loopback alias is mapped separately, not by the LAN variable: $with_lan"
fi

without_lan="$(lan_maps K3D_API_HOST=127.0.0.2 K3D_API_PORT=6443 K3D_LAN_HOST=)"
[ -z "${without_lan}" ] ||
  fail "with no LAN host set, no LAN mapping may expand: $without_lan"

# K3D_LAN_HOST equal to K3D_API_HOST must not duplicate the mapping.
same_host="$(lan_maps K3D_API_HOST=127.0.0.2 K3D_API_PORT=6443 K3D_LAN_HOST=127.0.0.2)"
[ -z "${same_host}" ] ||
  fail "the same host twice must not map the port again: $same_host"

echo "    - LAN ingress publish host is declared"
