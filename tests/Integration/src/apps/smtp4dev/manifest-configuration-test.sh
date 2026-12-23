#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "SMTP4DEV MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating smtp4dev manifests"

WORKLOAD="src/apps/smtp4dev/k8s/smtp4dev.yaml"
INGRESS="src/apps/smtp4dev/k8s/ingress.yaml"
POLICY="src/apps/smtp4dev/k8s/network-policy.yaml"

echo "      - checking SMTP, IMAP and the web UI ports are exposed"
for port in 1025 1143 8080; do
  if ! grep -Eq "containerPort: $port([^0-9]|$)" "$WORKLOAD"; then
    fail "smtp4dev must expose port $port"
  fi
done
grep -Fq 'name: SERVEROPTIONS__PORT' "$WORKLOAD" && grep -Fq 'value: "1025"' "$WORKLOAD" ||
  fail "the SMTP server must listen on 1025"
grep -Fq 'name: SERVEROPTIONS__IMAPPORT' "$WORKLOAD" && grep -Fq 'value: "1143"' "$WORKLOAD" ||
  fail "the IMAP server must listen on 1143"
grep -A1 'name: SERVEROPTIONS__POP3PORT' "$WORKLOAD" | grep -Fq 'value: ""' ||
  fail "POP3 must be disabled with an empty port, since nothing consumes it"
grep -A1 'name: SERVEROPTIONS__AUTHENTICATIONREQUIRED' "$WORKLOAD" | grep -Fq 'value: "false"' ||
  fail "the local dev inbox must accept any login, as Mailpit did"
grep -A1 'name: SERVEROPTIONS__SMTPALLOWANYCREDENTIALS' "$WORKLOAD" | grep -Fq 'value: "true"' ||
  fail "the local dev inbox must accept any SMTP credentials"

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
if ! grep -Fq 'host: smtp4dev.${PLATFORM_DOMAIN}' "$INGRESS"; then
  fail "ingress must route smtp4dev.talos-cloud.local"
fi
if ! grep -Fq 'number: 8080' "$INGRESS"; then
  fail "ingress must target the web UI port"
fi

echo "      - checking the theme is injected into the derived image"
DOCKERFILE="src/apps/smtp4dev/Dockerfile"
for asset in app/talos-cloud-theme.css build/talos-cloud-theme.js build/talos-cloud-tokens.css; do
  grep -Fq "$asset" "$DOCKERFILE" || fail "the image must carry $asset"
done
grep -Fq 'index.html' "$DOCKERFILE" ||
  fail "the theme must be linked from the static index.html"
grep -Fq '</head>' "$DOCKERFILE" || fail "the build must guard the head injection"
CSS="src/apps/smtp4dev/app/talos-cloud-theme.css"
JS="src/design-system/js/talos-cloud-theme-cookie.js"
grep -Fq ':root[data-talos-cloud]' "$CSS" ||
  fail "the mapping must key on the attribute the cookie reader sets"
grep -Fq -- '--el-color-primary: var(--primary)' "$CSS" ||
  fail "the mapping must point Element Plus at the tokens"
grep -Fq -- '--el-bg-color: var(--surface)' "$CSS" ||
  fail "the mapping must point surfaces at the tokens"
grep -Fq -- '--el-text-color-primary: var(--foreground)' "$CSS" ||
  fail "the mapping must point ink at the tokens"
if grep -nE '#[0-9a-fA-F]{3,8}\b|(rgba?|hsla?|oklch|oklab)\([0-9]|:\s*(white|black|red|blue|green)\b' "$CSS"; then
  fail "the mapping must read the tokens, never a literal colour"
fi
grep -Fq 'talos-cloud-theme=' "$JS" || fail "the reader must read the shared cookie"
grep -Fq "setAttribute('data-talos-cloud'" "$JS" || fail "the reader must set data-talos-cloud"
grep -Fq "setAttribute('data-mode'" "$JS" || fail "the reader must set data-mode"
for variant_file in src/design-system/tokens/variants/*.json; do
  variant="$(basename "$variant_file" .json)"
  grep -Fq "'$variant'" "$JS" || fail "the reader must accept the $variant variant"
done
default_variant="$(jq -r '.meta.defaultVariant' src/design-system/tokens/talos-cloud.tokens.json)"
grep -Fq "var variant = '${default_variant}';" "$JS" ||
  fail "the reader's default must be the design system's default variant"

echo "      - checking nothing is forwarded to a real inbox"
# The relay options would turn the dev inbox into a path that really delivers.
if grep -Fq 'RELAYOPTIONS__' "$WORKLOAD" || grep -Fq 'RelayOptions' "$WORKLOAD"; then
  fail "smtp4dev must not be configured to relay mail"
fi

echo "      - checking the network policy"
for port in 1025 1143 8080; do
  if ! grep -Fq "port: $port" "$POLICY"; then
    fail "the policy must admit port $port"
  fi
done

echo "      - checking the senders can reach the mail server"
# Each sender's own egress policy admits only its dependencies, so a realm or
# a mailer pointed at this server needs an allowance here: without it the message
# is silently dropped and the app still promises it was sent.
for sender in keycloak forgejo nextcloud sites; do
  name="smtp4dev-allow-${sender}-smtp-egress"
  if [ "$sender" = nextcloud ]; then name="smtp4dev-allow-nextcloud-mail-egress"; fi
  if ! grep -Fq "$name" "$POLICY"; then
    fail "the policy must let $sender reach the mail server"
  fi
  allowance="$(awk -v name="$name" '$0 ~ "name: " name "$" {inside=1} inside && /^---/ {inside=0} inside' "$POLICY")"
  if ! printf '%s' "$allowance" | grep -Fq "app.kubernetes.io/name: $sender"; then
    fail "$name must select the $sender pods"
  fi
  # The target is what makes the edge real; the policy's own labels carry
  # smtp4dev's name too, so only the nested selector's indentation proves it.
  if ! printf '%s' "$allowance" | awk '/^  egress:/ { inside = 1 } inside' |
    grep -Eq '^ {12,}app\.kubernetes\.io/name: smtp4dev$'; then
    fail "$name must send its egress to the smtp4dev pods"
  fi
  if ! printf '%s' "$allowance" | grep -Fq 'port: 1025'; then
    fail "$name must open the SMTP port"
  fi
  if ! printf '%s' "$allowance" | grep -Fq 'policyTypes' \
    || ! printf '%s' "$allowance" | grep -Fq 'Egress'; then
    fail "$name must be an egress policy"
  fi
done
nextcloud_allowance="$(awk '/name: smtp4dev-allow-nextcloud-mail-egress/ {inside=1} inside && /^---/ {inside=0} inside' "$POLICY")"
printf '%s' "$nextcloud_allowance" | grep -Fq 'port: 1143' ||
  fail "Nextcloud's allowance must open the IMAP port its Mail app reads"

echo "      - checking IMAP is admitted to Nextcloud only"
ingress_rules="$(awk '/name: smtp4dev-allow-ingress/ {inside=1} inside && /^---/ {inside=0} inside' "$POLICY" |
  awk '/^    - from:/ {rule=""} {rule=rule $0 "\n"} /protocol: TCP/ {print rule "---"}')"
imap_rule="$(printf '%s' "$ingress_rules" | awk -v RS='---' '/port: 1143/' || true)"
[ -n "$imap_rule" ] || fail "the inbox's ingress rule must open IMAP 1143"
grep -Fq 'app.kubernetes.io/name: nextcloud' <<<"$imap_rule" ||
  fail "the IMAP rule must select the nextcloud pods"
if grep -Fq 'podSelector: {}' <<<"$imap_rule"; then
  fail "the IMAP rule must not admit every pod in the namespace"
fi

echo "      - checking a parked mail server takes the transports with it"
# Exercised on a stand-in tree: touching the real marker would park the
# developer's inbox, and the suite must be safe to interrupt.
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
repo_root="$PWD"
mkdir -p "$probe/src/apps/smtp4dev"
printf 'local\n' >"$probe/src/apps/smtp4dev/ENVIRONMENTS"
probe_available() {
  (cd "$probe" && TALOS_CLOUD_ENV=local bash -c '. "$1"; smtp4dev_available' _ "$repo_root/src/scripts/app-applies.sh")
}
if ! probe_available; then
  fail "an inbox the environment declares must report a transport"
fi
: >"$probe/src/apps/smtp4dev/DISABLED"
if probe_available; then
  fail "a DISABLED inbox must report no transport"
fi

echo "    - smtp4dev manifests are valid"
