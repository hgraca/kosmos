#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MAILPIT MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating mailpit manifests"

WORKLOAD="src/apps/mailpit/k8s/mailpit.yaml"
INGRESS="src/apps/mailpit/k8s/ingress.yaml"
POLICY="src/apps/mailpit/k8s/network-policy.yaml"

echo "      - checking both ports are exposed"
for port in 1025 8025; do
  if ! grep -Eq "containerPort: $port([^0-9]|$)" "$WORKLOAD"; then
    fail "mailpit must expose port $port"
  fi
done

echo "      - checking hardening and probes"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false' 'readOnlyRootFilesystem: true'; do
  if ! grep -Fq "$check" "$WORKLOAD"; then
    fail "missing hardening setting: $check"
  fi
done
if [ "$(grep -c 'Probe:' "$WORKLOAD")" -lt 3 ]; then
  fail "startup, readiness and liveness probes are required"
fi

echo "      - checking the UI is routed"
if ! grep -Fq 'host: mailpit.kosmos.local' "$INGRESS"; then
  fail "ingress must route mailpit.kosmos.local"
fi
if ! grep -Fq 'number: 8025' "$INGRESS"; then
  fail "ingress must target the web UI port"
fi

echo "      - checking the one branding lever is in use"
# Mailpit embeds its UI and offers no theme, stylesheet or logo override, so the
# label is the only thing that makes this inbox recognisably Kosmos's.
if ! grep -Fq 'name: MP_LABEL' "$WORKLOAD" || ! grep -Fq 'value: Kosmos dev mail' "$WORKLOAD"; then
  fail "the label is Mailpit's only branding lever; it must stay set"
fi

echo "      - checking nothing is forwarded to a real inbox"
# Mailpit can relay and forward; either turns the dev inbox into a path that
# really delivers the mail this cluster is meant to swallow.
for var in MP_SMTP_RELAY_ALL MP_SMTP_RELAY_MATCHING MP_SMTP_FORWARD_CONFIG; do
  if grep -Fq "$var" "$WORKLOAD"; then
    fail "$var would deliver development mail to a real address"
  fi
done

echo "      - checking the network policy"
if ! grep -Fq 'port: 1025' "$POLICY"; then
  fail "the policy must admit SMTP"
fi
if ! grep -Fq 'port: 8025' "$POLICY"; then
  fail "the policy must admit the UI"
fi

echo "      - checking the sender can reach the mail server"
# Both senders' own egress policies admit only their dependencies, so a realm or
# a mailer pointed at this server needs an allowance here: without it the message
# is silently dropped and the app still promises it was sent.
for sender in keycloak forgejo; do
  name="mailpit-allow-${sender}-smtp-egress"
  if ! grep -Fq "$name" "$POLICY"; then
    fail "the policy must let $sender reach the mail server"
  fi
  allowance="$(awk -v name="$name" '$0 ~ "name: " name "$" {inside=1} inside && /^---/ {inside=0} inside' "$POLICY")"
  if ! printf '%s' "$allowance" | grep -Fq "app.kubernetes.io/name: $sender"; then
    fail "$name must select the $sender pods"
  fi
  # The target is what makes the edge real; the policy's own labels carry
  # mailpit's name too, so only the nested selector's indentation proves it.
  if ! printf '%s' "$allowance" | awk '/^  egress:/ { inside = 1 } inside' |
    grep -Eq '^ {12,}app\.kubernetes\.io/name: mailpit$'; then
    fail "$name must send its egress to the mailpit pods"
  fi
  if ! printf '%s' "$allowance" | grep -Fq 'port: 1025'; then
    fail "$name must open the SMTP port"
  fi
  if ! printf '%s' "$allowance" | grep -Fq 'policyTypes' \
    || ! printf '%s' "$allowance" | grep -Fq 'Egress'; then
    fail "$name must be an egress policy"
  fi
done

echo "      - checking a parked mail server takes the transports with it"
# Exercised on a stand-in tree: touching the real marker would park the
# developer's inbox, and the suite must be safe to interrupt.
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
repo_root="$PWD"
mkdir -p "$probe/src/apps/mailpit"
printf 'local\n' >"$probe/src/apps/mailpit/ENVIRONMENTS"
probe_available() {
  (cd "$probe" && KOSMOS_ENV=local bash -c '. "$1"; mailpit_available' _ "$repo_root/src/scripts/mailpit-available.sh")
}
if ! probe_available; then
  fail "an inbox the environment declares must report a transport"
fi
: >"$probe/src/apps/mailpit/DISABLED"
if probe_available; then
  fail "a DISABLED inbox must report no transport"
fi

echo "    - mailpit manifests are valid"
