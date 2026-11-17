#!/usr/bin/env bash
# Refuses a cluster subnet that this host already routes somewhere else.
#
# The cluster's Docker network takes a /16. Docker's default pool is 172.16/12,
# the range most VPNs also hand out, so a bridge that lands on a VPN subnet makes
# `dev br-…` win over the VPN route and every host behind it goes dark — for
# other projects too, not just this one. k3d reads this before it creates the
# network, so a bad subnet fails here instead of after the fact.
#
#   bash scripts/check-subnet.sh 198.18.0.0/16 [cluster]
set -euo pipefail

cidr="${1:-}"
cluster="${2:-kosmos}"
if [ -z "${cidr}" ]; then
    echo "ERROR: usage: check-subnet.sh <a.b.0.0/16>" >&2
    exit 1
fi

base="${cidr%/*}"
prefix="${cidr#*/}"

if [ "${base}" = "${cidr}" ] || [ "${prefix}" != "16" ]; then
    echo "ERROR: give a /16 network, e.g. 198.18.0.0/16" >&2
    exit 1
fi

IFS=. read -r o1 o2 o3 o4 <<<"${base}"
if [ "${o3:-x}" != "0" ] || [ "${o4:-x}" != "0" ]; then
    echo "ERROR: a /16 network address ends in .0.0, got ${base}" >&2
    exit 1
fi

# The cluster's own bridge already owns its subnet once it exists; that is the
# one route this guard must not object to.
own_dev=""
if command -v docker >/dev/null 2>&1; then
    id="$(docker network inspect "k3d-${cluster}" --format '{{.Id}}' 2>/dev/null || true)"
    [ -n "${id}" ] && own_dev="br-${id:0:12}"
fi

conflict=0
for probe in "${o1}.${o2}.1.1" "${o1}.${o2}.128.1" "${o1}.${o2}.254.1"; do
    route="$(ip route get "${probe}" 2>/dev/null | head -n1)" || true

    # Through a gateway means the host has no interface of its own in this
    # range: nothing to shadow.
    if grep -q ' via ' <<<"${route}"; then
        continue
    fi

    dev="$(awk '{for (i = 1; i < NF; i++) if ($i == "dev") print $(i + 1)}' <<<"${route}")"
    case "${dev}" in
        "" | lo) continue ;;
        "${own_dev}") continue ;;
    esac

    echo "ERROR: ${probe} routes through '${dev}', not a gateway." >&2
    echo "       ${cidr} would shadow that network — a VPN or another bridge." >&2
    echo "       Pick a subnet outside it and set K3D_SUBNET." >&2
    conflict=1
done

[ "${conflict}" -eq 0 ] || exit 1
echo "    subnet ${cidr} is clear of the host's routes"
