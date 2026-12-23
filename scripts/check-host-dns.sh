#!/usr/bin/env bash
# Checks that the host resolves *.talos-cloud.local, including a per-user hostname.
# No root needed — this is the verification half of scripts/install-host-dns.sh.
set -euo pipefail

PLATFORM_NAME="${PLATFORM_NAME:-talos-cloud}"
DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME}.local}"
LOOPBACK="${K3D_API_HOST:-127.0.0.2}"
EXPECTED="${K3D_LAN_HOST:-${LOOPBACK}}"
DNSMASQ_CONF="${TALOS_CLOUD_DNSMASQ_CONF:-/etc/dnsmasq.d/${PLATFORM_NAME}.conf}"
fail=0

check() {
    local name="$1" expected="$2" actual
    actual="$(getent hosts "${name}" 2>/dev/null | awk 'NR==1 {print $1}' || true)"
    # Both addresses are published ingress: /etc/hosts answers the fixed names on
    # the loopback alias even when dnsmasq answers the LAN host.
    if [ "${actual}" = "${expected}" ] || [ "${actual}" = "${LOOPBACK}" ]; then
        printf '  ok    %-30s %s\n' "${name}" "${actual}"
    else
        printf '  FAIL  %-30s got %s, want %s\n' "${name}" "${actual:-<none>}" "${expected}"
        fail=1
    fi
}

check_dnsmasq() {
    local want="$1" listen
    listen="$(grep -E '^listen-address=' "${DNSMASQ_CONF}" 2>/dev/null || true)"
    # /etc/hosts answers the fixed names on the loopback alias either way, so
    # resolution alone cannot tell the LAN answer is provisioned.
    if printf '%s\n' "${listen}" | tr ',' '\n' | grep -Fxq "${want}" &&
        grep -Fxq "address=/.${DOMAIN}/${want}" "${DNSMASQ_CONF}" 2>/dev/null; then
        printf '  ok    %-30s %s\n' "dnsmasq answer" "${want}"
    else
        printf '  FAIL  %-30s %s does not name %s\n' "dnsmasq answer" "${DNSMASQ_CONF}" "${want}"
        fail=1
    fi
}

echo "${PLATFORM_NAME} host resolution"
check "${DOMAIN}" "${EXPECTED}"
check "www.${DOMAIN}" "${EXPECTED}"
check "git.${DOMAIN}" "${EXPECTED}"
check "auth.${DOMAIN}" "${EXPECTED}"
check "smtp4dev.${DOMAIN}" "${EXPECTED}"
# A name that exists only as a wildcard: proves the whole domain is handled,
# not just the entries in /etc/hosts.
check "user1.${DOMAIN}" "${EXPECTED}"
check "someone-new.${DOMAIN}" "${EXPECTED}"

if [ "${EXPECTED}" != "${LOOPBACK}" ]; then
    check_dnsmasq "${EXPECTED}"
fi

if [ "${fail}" -ne 0 ]; then
    echo
    echo "Install or repair with: make host-dns"
    exit 1
fi
echo "All names resolve."
