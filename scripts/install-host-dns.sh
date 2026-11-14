#!/usr/bin/env bash
# Teaches the host to resolve *.kosmos.local — including per-user hosts such as
# user1.kosmos.local — without touching /etc/hosts.
#
# Shape: systemd-resolved keeps the stub on 127.0.0.53 and forwards only the
# kosmos.local domain to a dnsmasq instance on 127.0.0.2:53, which answers every
# name in that domain with the ingress address. Nothing else changes.
#
# Needs root. Idempotent: re-running rewrites the same two files.
set -euo pipefail

INGRESS_IP="${KOSMOS_INGRESS_IP:-127.0.0.2}"
DOMAIN="kosmos.local"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run me with sudo: sudo bash scripts/install-host-dns.sh" >&2
    exit 1
fi

echo "==> dnsmasq for *.${DOMAIN}"
cat > /etc/dnsmasq.d/kosmos.conf <<EOF
# Managed by Kosmos (scripts/install-host-dns.sh).
# Answers every name under ${DOMAIN}: the wildcard /etc/hosts cannot express.
listen-address=${INGRESS_IP}
bind-interfaces
address=/.${DOMAIN}/${INGRESS_IP}
# This instance serves one domain only; resolved does the rest.
no-resolv
no-hosts
EOF

systemctl enable dnsmasq >/dev/null 2>&1 || true
systemctl restart dnsmasq

echo "==> split DNS in systemd-resolved"
mkdir -p /etc/systemd/resolved.conf.d
cat > /etc/systemd/resolved.conf.d/kosmos.conf <<EOF
# Managed by Kosmos (scripts/install-host-dns.sh).
# Only ${DOMAIN} goes to the dnsmasq above; all other queries are untouched.
[Resolve]
DNS=${INGRESS_IP}
Domains=~${DOMAIN}
EOF

systemctl restart systemd-resolved
resolvectl flush-caches 2>/dev/null || true

echo "==> verifying"
for name in "${DOMAIN}" "www.${DOMAIN}" "user1.${DOMAIN}"; do
    printf '    %-28s ' "${name}"
    if getent hosts "${name}" >/dev/null 2>&1; then
        getent hosts "${name}" | awk '{print $1}'
    else
        echo "NOT RESOLVED"
    fi
done

echo "==> done. Remove with: sudo rm /etc/dnsmasq.d/kosmos.conf /etc/systemd/resolved.conf.d/kosmos.conf && sudo systemctl restart dnsmasq systemd-resolved"
