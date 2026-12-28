#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MAIL ROUTING TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that a message reaches the environment's mail server"

POLICY="src/apps/smtp4dev/k8s/network-policy.yaml"
INBUXA_POLICY="src/apps/inbuxa/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "Missing smtp4dev policy: $POLICY"
[ -f "$INBUXA_POLICY" ] || fail "Missing inbuxa policy: $INBUXA_POLICY"

# A checkout can hold dependency dumps the scan must never read.
scan() { # <pattern> [path...]
  grep -rIn --exclude-dir=node_modules --exclude-dir=dist --exclude-dir=.git -E "$@" 2>/dev/null || true
}

echo "      - checking the configured mail transports are the dev inbox or Inbuxa"
# Local mail goes to the dev inbox; staging and prod submit through Inbuxa's
# mail host, named from PLATFORM_DOMAIN at render time and never a literal.
hosts="$(scan 'SMTP_ADDR[[:space:]]*=[[:space:]]*[^[:space:]]+' src/apps |
  sed -E 's/.*SMTP_ADDR[[:space:]]*=[[:space:]]*//' | tr -d '\r' | sort -u)"
for host in $hosts; do
  case "$host" in
    smtp4dev | 'mail.__DOMAIN__') ;;
    *) fail "a mail transport points at $host, not smtp4dev or Inbuxa" ;;
  esac
done
# The realm's transport: smtp4dev under local, Inbuxa's mail host on 465 else.
grep -Fq 'REALM_SMTP_JSON="{\"host\":\"smtp4dev\",\"port\":\"1025\"' src/apps/keycloak/scripts/realm-attributes.sh ||
  fail "the local realm must send through smtp4dev"
grep -Fq -- '--arg host "mail.${PLATFORM_DOMAIN}"' src/apps/keycloak/scripts/realm-attributes.sh &&
  grep -Fq 'port: "465"' src/apps/keycloak/scripts/realm-attributes.sh ||
  fail "the shared realm must send through Inbuxa's mail host on 465"
# The Nextcloud seed writes the Mail app's provisioning config outside src/apps:
# local reads the dev inbox, staging and prod read Inbuxa's mail host.
if grep -Fq 'mail:provisioning:create' src/apps/nextcloud/scripts/seed.sh; then
  grep -Fq 'mail_provisioning_host="smtp4dev"' src/apps/nextcloud/scripts/seed.sh ||
    fail "the local provisioned Mail account's host is not smtp4dev"
  grep -Fq 'mail_provisioning_host="mail.${PLATFORM_DOMAIN}"' src/apps/nextcloud/scripts/seed.sh ||
    fail "the shared provisioned Mail account's host is not Inbuxa"
fi

echo "      - finding the apps that can send mail"
# The words a mail client is configured with. A hit that is not a sender is
# listed below rather than dropped, so a new hit fails loudly instead of hiding.
# The mail servers themselves carry these words; they receive mail, they do not
# send it. A reserved hostname in the sign-up list is one such hit: `smtp4dev`
# is an address the portal refuses, not a transport any app sends through.
senders=""
for app_dir in src/apps/*/; do
  app="$(basename "$app_dir")"
  mail_hits="$(grep -rIn --exclude-dir=node_modules --exclude-dir=dist \
    --include='*.sh' --include='*.js' --include='*.mjs' --include='*.yaml' --include='*.yml' \
    --include='*.ini' --include='*.template' --include='*.json' \
    -iE 'smtp|mailer|nodemailer|sendmail|mail_host|mail_url' "$app_dir" 2>/dev/null |
    grep -vE "^[^:]+:[0-9]+:[[:space:]]*'smtp4dev',?\$" || true)"
  if [ -n "$mail_hits" ]; then
    senders="$senders $app"
  fi
done
senders="$(printf '%s\n' $senders | grep -vxE 'smtp4dev|inbuxa' | sort -u | tr '\n' ' ' || true)"
[ -n "${senders// /}" ] || fail "no mail sender found: the scan is broken"

# One block of the smtp4dev policy admits one sender's egress on the SMTP port.
# The policy's own labels name smtp4dev, and the allowance's `to` names smtp4dev
# again; only the top-level podSelector names the app that is being admitted.
policy_selectors() {
  awk -v RS='---' '/policyTypes/ && /Egress/ && /port: 1025/' "$POLICY" |
    awk '/^  podSelector:/ { found = 1; next }
         found && /^      app.kubernetes.io\/name: / { print $2; found = 0 }' |
    sort -u
}

# What each allowance's egress actually points at. A `to` that drifts still
# leaves the sender selected, so the destination needs its own assertion.
# mawk has no open-ended interval, so the depth is measured, not matched.
policy_targets() {
  awk -v RS='---' '/policyTypes/ && /Egress/ && /port: 1025/' "$POLICY" |
    awk '/^  egress:/ { inside = 1 }
         inside && /app.kubernetes.io\/name: / {
           match($0, /^ */)
           if (RLENGTH >= 12) print $2
         }' |
    sort
}

allows_sender() { # <app>
  policy_selectors | grep -Fxq "$1"
}

echo "      - checking every sender is admitted by the dev inbox"
for app in $senders; do
  allows_sender "$app" || fail "smtp4dev's policy must admit $app, which sends mail"
done
if [ "$(policy_selectors | wc -l)" -ne "$(policy_targets | wc -l)" ]; then
  fail "every allowance must name the mail server it sends to"
fi
for target in $(policy_targets); do
  [ "$target" = "smtp4dev" ] || fail "an allowance sends mail to $target, not smtp4dev"
done

echo "      - checking no admitted sender is one that never sends"
admitted="$(policy_selectors)"
for app in $admitted; do
  case " $senders " in
    *" $app "*) ;;
    *) fail "smtp4dev admits $app, which configures no mail transport" ;;
  esac
done

echo "      - checking every sender is admitted by Inbuxa on its submissions port"
inbuxa_allows() { # <app> <port>
  awk -v RS='---' -v app="$1" -v port="$2" '
    /policyTypes/ && /Egress/ && index($0, "port: " port) && index($0, "app.kubernetes.io/name: inbuxa") {
      n = split($0, lines, "\n")
      sel = 0
      for (i = 1; i <= n; i++) {
        if (lines[i] ~ /^  podSelector:/) { sel = 1; continue }
        if (sel && lines[i] ~ /^      app.kubernetes.io\/name: /) {
          sub(/^      app.kubernetes.io\/name: /, "", lines[i])
          if (lines[i] == app) found = 1
          sel = 0
        }
      }
    }
    END { exit !found }' "$INBUXA_POLICY"
}
for app in keycloak forgejo nextcloud sites sites-importer; do
  inbuxa_allows "$app" 465 ||
    fail "inbuxa's policy must admit $app on its submissions port"
done
if inbuxa_allows keycloak 993; then
  fail "inbuxa must not open IMAPS to a sender that does not read mail"
fi
# Inbuxa's own ingress opens the mail ports and the admin API for the seeder.
grep -Fq 'name: inbuxa-allow-ingress' "$INBUXA_POLICY" ||
  fail "inbuxa must open its mail listeners"
grep -Fq 'name: inbuxa-allow-seeder-egress' "$INBUXA_POLICY" ||
  fail "inbuxa must admit the seeder's admin API egress"
# The body of each allowance also names the inbuxa pods, not a bare ipBlock.
awk -v RS='---' '/name: inbuxa-allow-nextcloud-mail-egress/' "$INBUXA_POLICY" |
  grep -Fq 'port: 993' ||
  fail "Inbuxa's Nextcloud allowance must open IMAPS for the Mail app"

echo "    - mail reaches the environment's mail server only through its transport"
