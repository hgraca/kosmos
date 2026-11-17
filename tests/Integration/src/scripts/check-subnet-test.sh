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
# docker0 owns 172.17.0.0/16 whenever Docker runs, so a probe cannot miss it.
if bash "$GUARD" 172.17.0.0/16 >/dev/null 2>&1; then
  fail "172.17.0.0/16 is docker0's and must be refused"
fi

echo "      - checking malformed input is refused rather than guessed at"
for bad in "" "198.18.0.0" "198.18.0.0/24" "198.18.1.0/16"; do
  if bash "$GUARD" ${bad:+"$bad"} >/dev/null 2>&1; then
    fail "'$bad' must be refused"
  fi
done

echo "      - checking the configured subnet passes the same guard"
subnet="$(sed -n 's/^K3D_SUBNET ?= //p' "$MAKEFILE")"
[ -n "$subnet" ] || fail "the Makefile must declare K3D_SUBNET"
bash "$GUARD" "$subnet" "$(sed -n 's/^K3D_CLUSTER ?= //p' "$MAKEFILE")" >/dev/null ||
  fail "the configured subnet $subnet is not clear"

echo "      - checking the cluster is created on that subnet, guarded"
grep -Fq -- '--subnet "$(K3D_SUBNET)"' "$MAKEFILE" ||
  fail "k3d cluster create must pass --subnet"
if ! grep -Fq 'bash scripts/check-subnet.sh "$(K3D_SUBNET)" "$(K3D_CLUSTER)"' "$MAKEFILE"; then
  fail "make up must run the guard before creating the cluster"
fi

echo "    cluster subnet guard is valid"
