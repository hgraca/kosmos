#!/usr/bin/env bash
# The host's dnsmasq answers *.talos-cloud.local on the loopback alias and, when a LAN
# publish host is set, listens there and answers that address — the phones reach
# it over the tailnet.

set -euo pipefail

fail() {
  echo "HOST DNS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the host DNS configuration"

INSTALL="scripts/install-host-dns.sh"
CHECK="scripts/check-host-dns.sh"
for f in "$INSTALL" "$CHECK"; do
  [ -f "$f" ] || fail "missing $f"
done

default_out="$(K3D_LAN_HOST= K3D_API_HOST=127.0.0.2 bash "$INSTALL" --print)" ||
  fail "the script must support --print without root"
if K3D_LAN_HOST= K3D_API_HOST=127.0.0.2 bash "$INSTALL" --bogus >/dev/null 2>&1; then
  fail "an unknown argument must be refused, not fall through to the install"
fi
if K3D_LAN_HOST= K3D_API_HOST=127.0.0.2 bash "$INSTALL" --print extra >/dev/null 2>&1; then
  fail "arguments after --print must be refused"
fi
grep -Fxq 'listen-address=127.0.0.2' <<<"$default_out" ||
  fail "with no LAN host set, dnsmasq must listen on 127.0.0.2 alone: $default_out"
grep -Fxq 'address=/.talos-cloud.local/127.0.0.2' <<<"$default_out" ||
  fail "with no LAN host set, dnsmasq must answer 127.0.0.2: $default_out"
# Without no-hosts, dnsmasq serves the host's /etc/hosts entries, telling a LAN
# client to connect to its own loopback.
grep -Fxq 'no-hosts' <<<"$default_out" ||
  fail "the dnsmasq config must ignore the host's /etc/hosts: $default_out"
# listen-address with bind-interfaces fails to start on an absent address.
grep -Fxq 'bind-dynamic' <<<"$default_out" ||
  fail "dnsmasq must follow a late LAN address instead of failing to bind: $default_out"
# Without no-resolv, a LAN or tailnet client gets an open forwarding resolver.
grep -Fxq 'no-resolv' <<<"$default_out" ||
  fail "dnsmasq must not forward queries outside talos-cloud.local: $default_out"
# Both drop-ins are read by other users; the caller's umask must not close them.
grep -Fq 'chmod 0644 "${DNSMASQ_FILE}"' "$INSTALL" ||
  fail "the dnsmasq config must be readable by the resolved user and the checker"
grep -Fq 'chmod 0644 "${RESOLVED_FILE}"' "$INSTALL" ||
  fail "the resolved drop-in must be readable by the systemd-resolve user"

lan_out="$(K3D_LAN_HOST=192.168.68.131 K3D_API_HOST=127.0.0.2 bash "$INSTALL" --print)"
grep -Fxq 'listen-address=127.0.0.2,192.168.68.131' <<<"$lan_out" ||
  fail "the LAN host must be a listen address beside 127.0.0.2: $lan_out"
grep -Fxq 'address=/.talos-cloud.local/192.168.68.131' <<<"$lan_out" ||
  fail "the answer must name the LAN host: $lan_out"

# check-host-dns.sh must expect the same address the installer answers.
stub="$(mktemp -d)"
trap 'rm -rf "$stub"' EXIT

# The printed config block doubles as the installed config the check reads.
conf_from_print() {
  sed -n '/^==> \/etc\/dnsmasq.d\/talos-cloud.conf$/,/^==> \/etc\/systemd/p' |
    sed '1d;$d'
}
printf '%s\n' "$default_out" | conf_from_print >"$stub/loopback.conf"
printf '%s\n' "$lan_out" | conf_from_print >"$stub/lan.conf"

cat >"$stub/getent" <<'EOF'
#!/usr/bin/env bash
printf '192.168.68.131 %s\n' "${2:-name}"
EOF
chmod +x "$stub/getent"

if ! PATH="$stub:$PATH" K3D_LAN_HOST=192.168.68.131 K3D_API_HOST=127.0.0.2 \
  TALOS_CLOUD_DNSMASQ_CONF="$stub/lan.conf" bash "$CHECK" >/dev/null; then
  fail "check-host-dns.sh must expect the LAN host when K3D_LAN_HOST is set"
fi
if PATH="$stub:$PATH" K3D_LAN_HOST= K3D_API_HOST=127.0.0.2 \
  TALOS_CLOUD_DNSMASQ_CONF="$stub/loopback.conf" bash "$CHECK" >/dev/null 2>&1; then
  fail "check-host-dns.sh must expect 127.0.0.2 when no LAN host is set"
fi
# dnsmasq still configured for loopback answers wildcard names with the loopback
# alias while the LAN host is expected: the check must not pass.
if PATH="$stub:$PATH" K3D_LAN_HOST=192.168.68.131 K3D_API_HOST=127.0.0.2 \
  TALOS_CLOUD_DNSMASQ_CONF="$stub/loopback.conf" bash "$CHECK" >/dev/null 2>&1; then
  fail "check-host-dns.sh must fail when dnsmasq is not configured for the LAN host"
fi

# /etc/hosts answers the fixed names on the loopback alias beside the LAN host.
cat >"$stub/getent" <<'EOF'
#!/usr/bin/env bash
printf '127.0.0.2 %s\n' "${2:-name}"
EOF
if ! PATH="$stub:$PATH" K3D_LAN_HOST=192.168.68.131 K3D_API_HOST=127.0.0.2 \
  TALOS_CLOUD_DNSMASQ_CONF="$stub/lan.conf" bash "$CHECK" >/dev/null; then
  fail "check-host-dns.sh must accept the loopback alias while the LAN host is published"
fi

echo "    - host DNS configuration is valid"
