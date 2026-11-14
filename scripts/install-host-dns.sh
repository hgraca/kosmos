#!/usr/bin/env bash
# Teaches the host to resolve *.kosmos.local — including per-user hosts such as
# user1.kosmos.local — without touching /etc/hosts.
#
# Shape: systemd-resolved keeps the stub on 127.0.0.53 and forwards only the
# kosmos.local domain to a dnsmasq instance on 127.0.0.2:53, which answers every
# name in that domain with the ingress address. Nothing else changes.
#
# The distro's dnsmasq packaging is absent here (only the binary is installed),
# so this ships its own config and unit rather than depending on a conf-dir that
# may not exist.
#
# Needs root. Idempotent: re-running rewrites the same three files.
set -euo pipefail

INGRESS_IP="${KOSMOS_INGRESS_IP:-127.0.0.2}"
DOMAIN="kosmos.local"
CONF_DIR="/etc/kosmos"
CONF_FILE="${CONF_DIR}/dnsmasq.conf"
UNIT="/etc/systemd/system/kosmos-dns.service"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run me with sudo: sudo bash scripts/install-host-dns.sh" >&2
    exit 1
fi

echo "==> dnsmasq for *.${DOMAIN}"
mkdir -p "${CONF_DIR}"
cat > "${CONF_FILE}" <<EOF
# Managed by Kosmos (scripts/install-host-dns.sh).
# Answers every name under ${DOMAIN}: the wildcard /etc/hosts cannot express.
listen-address=${INGRESS_IP}
bind-interfaces
address=/.${DOMAIN}/${INGRESS_IP}
# This instance serves one domain only; resolved does the rest.
no-resolv
no-hosts
EOF

/usr/sbin/dnsmasq --test --conf-file="${CONF_FILE}"

cat > "${UNIT}" <<EOF
# Managed by Kosmos (scripts/install-host-dns.sh).
[Unit]
Description=Kosmos wildcard DNS for *.${DOMAIN}
After=network.target

[Service]
Type=simple
ExecStart=/usr/sbin/dnsmasq --keep-in-foreground --conf-file=${CONF_FILE}
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable kosmos-dns >/dev/null 2>&1 || true
systemctl restart kosmos-dns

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
echo "  sudo systemctl disable --now kosmos-dns"
echo "  sudo rm ${UNIT} ${CONF_FILE} /etc/systemd/resolved.conf.d/kosmos.conf"
echo "  sudo systemctl daemon-reload && sudo systemctl restart systemd-resolved"
