#!/usr/bin/env bash
# Teaches the host to resolve *.talos-cloud.local — including per-user hosts such as
# user1.talos-cloud.local — without touching /etc/hosts.
#
# This is the packaged-dnsmasq setup: one file in /etc/dnsmasq.d, and
# systemd-resolved delegating only the talos-cloud.local domain to it. The package
# itself is installed by SystemSetup (`do_dnsmasq`), because it is host setup
# rather than project state.
#
#   sudo apt install dnsmasq      # once, or run SystemSetup's do_dnsmasq
#   make host-dns                 # prints the sudo command with its env
set -euo pipefail

INGRESS_IP="${K3D_LAN_HOST:-${K3D_API_HOST:-127.0.0.2}}"
PLATFORM_NAME="${PLATFORM_NAME:-talos-cloud}"
DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME}.local}"
DNSMASQ_FILE="/etc/dnsmasq.d/${PLATFORM_NAME}.conf"
RESOLVED_FILE="/etc/systemd/resolved.conf.d/${PLATFORM_NAME}.conf"
RESOLVER="${K3D_API_HOST:-127.0.0.2}"
LISTEN_ADDRESS="${RESOLVER}"
[ "${INGRESS_IP}" = "${RESOLVER}" ] || LISTEN_ADDRESS="${RESOLVER},${INGRESS_IP}"

DNSMASQ_CONF="# Managed by ${PLATFORM_NAME} (scripts/install-host-dns.sh).
# Every name under ${DOMAIN} answers at the k3d ingress: the wildcard /etc/hosts
# cannot express. bind-dynamic keeps dnsmasq off systemd-resolved's stub and
# follows an address that appears later, so a lease change cannot stop it.
# no-hosts keeps the host's own loopback entries out of the answers; no-resolv
# refuses every other name, so a LAN client gains no forwarding resolver.
bind-dynamic
no-hosts
no-resolv
listen-address=${LISTEN_ADDRESS}
address=/.${DOMAIN}/${INGRESS_IP}"

RESOLVED_CONF="# Managed by ${PLATFORM_NAME} (scripts/install-host-dns.sh).
# Only ${DOMAIN} goes to dnsmasq; every other query is untouched.
[Resolve]
DNS=${RESOLVER}
Domains=~${DOMAIN}"

if [ "$#" -gt 1 ]; then
    echo "ERROR: usage: bash scripts/install-host-dns.sh [--print]" >&2
    exit 2
fi

case "${1:-}" in
    "")
        ;;
    --print)
        printf '%s\n' "==> ${DNSMASQ_FILE}" "${DNSMASQ_CONF}" \
            "==> ${RESOLVED_FILE}" "${RESOLVED_CONF}"
        exit 0
        ;;
    *)
        echo "ERROR: usage: bash scripts/install-host-dns.sh [--print]" >&2
        exit 2
        ;;
esac

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run me with sudo — see 'make host-dns' (prints the sudo command with its env)" >&2
    exit 1
fi

if ! command -v dnsmasq >/dev/null 2>&1 || [ ! -d /etc/dnsmasq.d ]; then
    echo "ERROR: the dnsmasq package is not installed." >&2
    echo "       Install it with 'sudo apt install dnsmasq' or SystemSetup's do_dnsmasq." >&2
    exit 1
fi

# The legacy unit older checkouts installed is kosmos-dns; its name predates the
# platform rename and is not derived, so a host that still carries it is cleaned.
if [ -f /etc/systemd/system/kosmos-dns.service ]; then
    echo "==> removing the legacy kosmos-dns unit"
    systemctl disable --now kosmos-dns >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/kosmos-dns.service /etc/kosmos/dnsmasq.conf
    rmdir /etc/kosmos 2>/dev/null || true
    systemctl daemon-reload
fi

echo "==> ${DNSMASQ_FILE}"
printf '%s\n' "${DNSMASQ_CONF}" > "${DNSMASQ_FILE}"
chmod 0644 "${DNSMASQ_FILE}"

systemctl enable dnsmasq >/dev/null 2>&1 || true
systemctl restart dnsmasq

echo "==> split DNS in systemd-resolved"
mkdir -p /etc/systemd/resolved.conf.d
printf '%s\n' "${RESOLVED_CONF}" > "${RESOLVED_FILE}"
chmod 0644 "${RESOLVED_FILE}"

systemctl restart systemd-resolved
resolvectl flush-caches 2>/dev/null || true

echo "==> verifying"
for name in "${DOMAIN}" "www.${DOMAIN}" "user1.${DOMAIN}" "someone-new.${DOMAIN}"; do
    printf '    %-28s ' "${name}"
    if getent hosts "${name}" >/dev/null 2>&1; then
        getent hosts "${name}" | awk 'NR==1 {print $1}'
    else
        echo "NOT RESOLVED"
    fi
done

echo
echo "Remove with:"
echo "  sudo rm ${DNSMASQ_FILE} ${RESOLVED_FILE}"
echo "  sudo systemctl restart dnsmasq systemd-resolved"
