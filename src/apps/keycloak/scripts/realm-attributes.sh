#!/usr/bin/env bash
# Realm attributes the committed template cannot carry: each one depends on the
# environment, and a committed value would be wrong somewhere.
#
# Sourced, never executed. Sets:
#   REALM_BRUTE_FORCE      whether login attempts are throttled
#   REALM_RESET_PASSWORD   whether the sign-in page offers "Forgot password"
#   REALM_PASSWORD_POLICY  the password rule, or empty for none
#   REALM_SMTP_JSON        the smtpServer object, or empty when no mail transport
#
# Both consumers source it — the template render for a fresh cluster and the
# admin-API update for an existing one — so the two cannot disagree.
#
# shellcheck disable=SC2034  # the values are the interface, consumed by the caller

KOSMOS_ENV="${KOSMOS_ENV:-local}"
MAIL_APP="src/apps/mailpit"

# The apply loop's own rule, so the realm cannot disagree with what is deployed:
# a DISABLED app never runs, and an ENVIRONMENTS file limits it to the
# environments it names. Mailpit carries `local` alone, because an unauthenticated
# inbox may not sit on a shared instance.
realm_mail_available() {
    if [ -f "${MAIL_APP}/DISABLED" ]; then
        return 1
    fi
    if [ -f "${MAIL_APP}/ENVIRONMENTS" ] && ! grep -qw "$KOSMOS_ENV" "${MAIL_APP}/ENVIRONMENTS"; then
        return 1
    fi
    return 0
}

REALM_BRUTE_FORCE="true"

# Without a transport the reset link can only fail, so it is not offered at all.
if realm_mail_available; then
    REALM_SMTP_JSON='{"host":"mailpit","port":"1025","from":"no-reply@kosmos.local","fromDisplayName":"Kosmos","ssl":"false","starttls":"false","auth":"false"}'
    REALM_RESET_PASSWORD="true"
else
    # An empty object is a value, not the absence of one: it is what clears a
    # transport a realm already had, so a moved environment stops sending.
    REALM_SMTP_JSON="{}"
    REALM_RESET_PASSWORD="false"
fi

# A development password is the account's own username, so a policy here would
# reject every declared account at import.
if [ "$KOSMOS_ENV" = "local" ]; then
    REALM_PASSWORD_POLICY=""
else
    REALM_PASSWORD_POLICY="length(12) and notUsername and notEmail"
fi
