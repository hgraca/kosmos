#!/usr/bin/env bash
# Teaches the host to resolve *.kosmos.local — including per-user hosts such as
# user1.kosmos.local — without touching /etc/hosts.
#
# This is the packaged-dnsmasq setup: one file in /etc/dnsmasq.d, and
# systemd-resolved delegating only the kosmos.local domain to it. The package
# itself is installed by SystemSetup (`do_dnsmasq`), because it is host setup
# rather than project state.
#
#   sudo apt install dnsmasq      # once, or run SystemSetup's do_dnsmasq
#   sudo bash scripts/install-host-dns.sh
set -euo pipefail

INGRESS_IP="${KOSMOS_INGRESS_IP:-127.0.0.2}"
DOMAIN="kosmos.local"
RESOLVER="127.0.0.2"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run me with sudo: sudo bash scripts/install-host-dns.sh" >&2
    exit 1
fi

if ! command -v dnsmasq >/dev/null 2>&1 || [ ! -d /etc/dnsmasq.d ]; then
    echo "ERROR: the dnsmasq package is not installed." >&2
    echo "       Install it with 'sudo apt install dnsmasq' or SystemSetup's do_dnsmasq." >&2
    exit 1
fi

# Older checkouts of this repo ran their own dnsmasq unit; leave no trace.
if [ -f /etc/systemd/system/kosmos-dns.service ]; then
    echo "==> removing the previous kosmos-dns unit"
    systemctl disable --now kosmos-dns >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/kosmos-dns.service /etc/kosmos/dnsmasq.conf
    rmdir /etc/kosmos 2>/dev/null || true
    systemctl daemon-reload
fi

echo "==> /etc/dnsmasq.d/kosmos.conf"
cat > /etc/dnsmasq.d/kosmos.conf <<EOF
# Managed by Kosmos (scripts/install-host-dns.sh).
# Every name under ${DOMAIN} answers at the k3d ingress: the wildcard /etc/hosts
# cannot express. bind-interfaces keeps dnsmasq on the ingress address only, so
# it sits beside systemd-resolved's stub instead of fighting it for port 53.
bind-interfaces
listen-address=${RESOLVER}
address=/.${DOMAIN}/${INGRESS_IP}
EOF

systemctl enable dnsmasq >/dev/null 2>&1 || true
systemctl restart dnsmasq

echo "==> split DNS in systemd-resolved"
mkdir -p /etc/systemd/resolved.conf.d
cat > /etc/systemd/resolved.conf.d/kosmos.conf <<EOF
# Managed by Kosmos (scripts/install-host-dns.sh).
# Only ${DOMAIN} goes to dnsmasq; every other query is untouched.
[Resolve]
DNS=${RESOLVER}
Domains=~${DOMAIN}
EOF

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
echo "  sudo rm /etc/dnsmasq.d/kosmos.conf /etc/systemd/resolved.conf.d/kosmos.conf"
echo "  sudo systemctl restart dnsmasq systemd-resolved"
