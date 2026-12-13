#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "MAIL ROUTING TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that a message sent under local can only reach mailpit"

POLICY="src/apps/mailpit/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "Missing mailpit policy: $POLICY"

# A checkout can hold dependency dumps the scan must never read.
scan() { # <pattern> [path...]
  grep -rIn --exclude-dir=node_modules --exclude-dir=dist --exclude-dir=.git -E "$@" 2>/dev/null || true
}

echo "      - checking every configured mail host is the dev inbox"
hosts="$(scan 'SMTP_ADDR[[:space:]]*=[[:space:]]*[^[:space:]]+' src/apps |
  sed -E 's/.*SMTP_ADDR[[:space:]]*=[[:space:]]*//' | tr -d '\r' | sort -u)"
for host in $hosts; do
  [ "$host" = "mailpit" ] || fail "a mail transport points at $host, not mailpit"
done
# The realm's transport is JSON inside its attribute script.
realm_hosts="$(scan '"host"[[:space:]]*:[[:space:]]*"[^"]*"' src/apps/keycloak/scripts |
  sed -E 's/.*"host"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/' | sort -u)"
for host in $realm_hosts; do
  [ "$host" = "mailpit" ] || fail "the realm's mail transport points at $host, not mailpit"
done

echo "      - finding the apps that can send mail"
# The words a mail client is configured with. A hit that is not a sender is
# listed below rather than dropped, so a new hit fails loudly instead of hiding.
senders=""
for app_dir in src/apps/*/; do
  app="$(basename "$app_dir")"
  if grep -rIq --exclude-dir=node_modules --exclude-dir=dist \
    --include='*.sh' --include='*.js' --include='*.mjs' --include='*.yaml' --include='*.yml' \
    --include='*.ini' --include='*.template' --include='*.json' \
    -iE 'smtp|mailer|nodemailer|sendmail|mail_host|mail_url' "$app_dir" 2>/dev/null; then
    senders="$senders $app"
  fi
done
# The inbox itself carries these words; it receives mail, it does not send it.
senders="$(printf '%s\n' $senders | grep -vx 'mailpit' | sort -u | tr '\n' ' ' || true)"
[ -n "${senders// /}" ] || fail "no mail sender found: the scan is broken"

# One block of the mailpit policy admits one sender's egress on the SMTP port.
# The policy's own labels name mailpit, and the allowance's `to` names mailpit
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
  allows_sender "$app" || fail "mailpit's policy must admit $app, which sends mail"
done
if [ "$(policy_selectors | wc -l)" -ne "$(policy_targets | wc -l)" ]; then
  fail "every allowance must name the mail server it sends to"
fi
for target in $(policy_targets); do
  [ "$target" = "mailpit" ] || fail "an allowance sends mail to $target, not mailpit"
done

echo "      - checking no admitted sender is one that never sends"
admitted="$(policy_selectors)"
for app in $admitted; do
  case " $senders " in
    *" $app "*) ;;
    *) fail "mailpit admits $app, which configures no mail transport" ;;
  esac
done

echo "    - development mail can only reach mailpit"
