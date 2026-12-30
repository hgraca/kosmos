#!/usr/bin/env bash
# Realm attributes the committed template cannot carry: each one depends on the
# environment, and a committed value would be wrong somewhere.
#
# Sourced, never executed. Sets:
#   REALM_BRUTE_FORCE      whether login attempts are throttled
#   REALM_RESET_PASSWORD   whether the sign-in page offers "Forgot password"
#   REALM_PASSWORD_POLICY  the password rule, or empty for none
#   REALM_SMTP_JSON        the smtpServer object, or empty when no mail transport
#   REALM_SMTP_UPDATE      whether the apply pass may write smtpServer itself;
#                          the seeder owns it where Inbuxa runs
#
# Both consumers source it — the template render for a fresh cluster and the
# admin-API update for an existing one — so the two cannot disagree.
#
# shellcheck disable=SC2034  # the values are the interface, consumed by the caller

TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}"

# The apply loop's own rule, so the realm cannot disagree with what is deployed;
# the same helper decides Forgejo's mailer.
# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh

REALM_BRUTE_FORCE="true"

# Without a transport the reset link can only fail, so it is not offered at all.
if smtp4dev_available; then
    PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
    REALM_SMTP_JSON="{\"host\":\"smtp4dev\",\"port\":\"1025\",\"from\":\"no-reply@${PLATFORM_DOMAIN}\",\"fromDisplayName\":\"Talos Cloud\",\"ssl\":\"false\",\"starttls\":\"false\",\"auth\":\"false\"}"
    REALM_SMTP_UPDATE="yes"
    REALM_RESET_PASSWORD="true"
elif inbuxa_available; then
    PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
    # The password is the seeder's no-reply app password; the realm template
    # carries an empty value until the seeder updates the live realm.
    REALM_SMTP_JSON="$(jq -nc \
        --arg host "mail.${PLATFORM_DOMAIN}" \
        --arg from "no-reply@${PLATFORM_DOMAIN}" \
        '{host: $host, port: "465", from: $from, fromDisplayName: "Talos Cloud",
          ssl: "true", starttls: "false", auth: "true", user: $from, password: ""}')"
    REALM_SMTP_UPDATE="no"
    REALM_RESET_PASSWORD="true"
else
    # An empty object is a value, not the absence of one: it is what clears a
    # transport a realm already had, so a moved environment stops sending.
    REALM_SMTP_JSON="{}"
    REALM_SMTP_UPDATE="yes"
    REALM_RESET_PASSWORD="false"
fi

# A development password is the account's own username, so a policy here would
# reject every declared account at import. The demo follows the same rule.
if [ "$TALOS_CLOUD_ENV" = "local" ] || [ "$TALOS_CLOUD_ENV" = "demo" ]; then
    REALM_PASSWORD_POLICY=""
else
    REALM_PASSWORD_POLICY="length(12) and notUsername and notEmail"
fi
