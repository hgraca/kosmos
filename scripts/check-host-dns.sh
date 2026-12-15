#!/usr/bin/env bash
# Checks that the host resolves *.kosmos.local, including a per-user hostname.
# No root needed — this is the verification half of scripts/install-host-dns.sh.
set -euo pipefail

DOMAIN="kosmos.local"
fail=0

check() {
    local name="$1" expected="$2" actual
    actual="$(getent hosts "${name}" 2>/dev/null | awk 'NR==1 {print $1}' || true)"
    if [ "${actual}" = "${expected}" ]; then
        printf '  ok    %-30s %s\n' "${name}" "${actual}"
    else
        printf '  FAIL  %-30s got %s, want %s\n' "${name}" "${actual:-<none>}" "${expected}"
        fail=1
    fi
}

echo "Kosmos host resolution"
check "${DOMAIN}" 127.0.0.2
check "www.${DOMAIN}" 127.0.0.2
check "git.${DOMAIN}" 127.0.0.2
check "auth.${DOMAIN}" 127.0.0.2
check "smtp4dev.${DOMAIN}" 127.0.0.2
# A name that exists only as a wildcard: proves the whole domain is handled,
# not just the entries in /etc/hosts.
check "user1.${DOMAIN}" 127.0.0.2
check "someone-new.${DOMAIN}" 127.0.0.2

if [ "${fail}" -ne 0 ]; then
    echo
    echo "Install or repair with: sudo bash scripts/install-host-dns.sh"
    exit 1
fi
echo "All names resolve."
