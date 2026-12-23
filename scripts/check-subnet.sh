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
cluster="${2:-talos-cloud}"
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

IFS=. read -r _ _ o3 o4 <<<"${base}"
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

# IPv4 as an int, to compare two prefixes.
ip_to_int() {
    local IFS=.
    read -r a b c d <<<"$1"
    echo $(( (a << 24) | (b << 16) | (c << 8) | d ))
}

conflict=0
while read -r route; do
    [ -n "${route}" ] || continue
    case "${route}" in
        default*) continue ;;
    esac

    # Through a gateway means the host has no interface of its own in this
    # range: nothing to shadow.
    if grep -q ' via ' <<<"${route}"; then
        continue
    fi

    dest="${route%% *}"
    case "${dest}" in
        */*) ;;
        *) continue ;;
    esac
    route_base="${dest%/*}"
    route_prefix="${dest#*/}"
    case "${route_prefix}" in
        '' | *[!0-9]*) continue ;;
    esac

    dev="$(awk '{for (i = 1; i < NF; i++) if ($i == "dev") print $(i + 1)}' <<<"${route}")"
    case "${dev}" in
        "" | lo) continue ;;
        "${own_dev}") continue ;;
    esac

    # A connected network inside the candidate, or one
    # wide enough to carry it, is in use either way.
    if [ "${route_prefix}" -le "${prefix}" ]; then
        short_base="${route_base}"
        short_prefix="${route_prefix}"
        long_base="${base}"
    else
        short_base="${base}"
        short_prefix="${prefix}"
        long_base="${route_base}"
    fi
    mask=$(( (0xFFFFFFFF << (32 - short_prefix)) & 0xFFFFFFFF ))
    if [ $(( $(ip_to_int "${long_base}") & mask )) -eq $(( $(ip_to_int "${short_base}") & mask )) ]; then
        echo "ERROR: ${dest} is routed on this host (dev ${dev})." >&2
        echo "       ${cidr} overlaps it — a VPN or another bridge." >&2
        echo "       Pick a subnet outside it and set K3D_SUBNET." >&2
        conflict=1
    fi
done < <(ip route show)

# An address the host holds is in use even when no
# connected route names its prefix (a VIP on lo).
while read -r ifname addr; do
    [ -n "${addr}" ] || continue
    [ "${ifname}" = "${own_dev}" ] && continue
    host_ip="${addr%/*}"
    case "${host_ip}" in
        127.*) continue ;;
    esac
    mask=$(( (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF ))
    if [ $(( $(ip_to_int "${host_ip}") & mask )) -eq $(( $(ip_to_int "${base}") & mask )) ]; then
        echo "ERROR: ${host_ip} is an address this host holds (${ifname})." >&2
        echo "       ${cidr} overlaps it — a VPN or another bridge." >&2
        echo "       Pick a subnet outside it and set K3D_SUBNET." >&2
        conflict=1
    fi
done < <(ip -4 -o addr show | awk '{print $2, $4}')

[ "${conflict}" -eq 0 ] || exit 1
echo "    subnet ${cidr} is clear of the host's routes"
