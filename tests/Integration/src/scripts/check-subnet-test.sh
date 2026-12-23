#!/usr/bin/env bash
# The cluster takes a Docker network of its own. If that subnet lands on a range
# this host already routes — a VPN, the LAN, another bridge — every host behind
# that route becomes unreachable, in other projects too. `make up` must refuse it
# before the network is created, not explain it afterwards.

set -euo pipefail

fail() {
  echo "CLUSTER SUBNET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the cluster subnet guard"

GUARD="scripts/check-subnet.sh"
MAKEFILE="Makefile"

[ -f "$GUARD" ] || fail "missing $GUARD"

echo "      - checking a subnet already in use on this host is refused"
# The subnet belongs to the host, so it cannot be a fixed default: Docker's
# bridge is not always 172.17/16, and another bridge or a VPN counts too.
cluster_net="$(sed -n 's/^K3D_SUBNET ?= //p' "$MAKEFILE")"
in_use=""
while IFS= read -r addr; do
  IFS=./ read -r o1 o2 _ _ <<<"$addr"
  candidate="${o1}.${o2}.0.0/16"
  [ -n "$candidate" ] || continue
  [ "$candidate" = "$cluster_net" ] && continue
  if ! bash "$GUARD" "$candidate" >/dev/null 2>&1; then
    in_use="$candidate"
    break
  fi
done < <(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}')
[ -n "$in_use" ] ||
  fail "no /16 this host owns is refused — the guard cannot protect the cluster"

echo "      - checking malformed input is refused rather than guessed at"
for bad in "" "198.18.0.0" "198.18.0.0/24" "198.18.1.0/16"; do
  if bash "$GUARD" ${bad:+"$bad"} >/dev/null 2>&1; then
    fail "'$bad' must be refused"
  fi
done

echo "      - checking the configured subnet passes the same guard"
subnet="$(sed -n 's/^K3D_SUBNET ?= //p' "$MAKEFILE")"
[ -n "$subnet" ] || fail "the Makefile must declare K3D_SUBNET"
bash "$GUARD" "$subnet" "$(sed -n 's/^PLATFORM_NAME ?= //p' "$MAKEFILE")" >/dev/null ||
  fail "the configured subnet $subnet is not clear"

echo "      - checking the cluster is created on that subnet, guarded"
grep -Fq -- '--subnet "$(K3D_SUBNET)"' "$MAKEFILE" ||
  fail "k3d cluster create must pass --subnet"
if ! grep -Fq 'bash scripts/check-subnet.sh "$(K3D_SUBNET)" "$(K3D_CLUSTER)"' "$MAKEFILE"; then
  fail "make up must run the guard before creating the cluster"
fi

echo "    cluster subnet guard is valid"
