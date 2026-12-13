#!/usr/bin/env bash
# Sourced, never executed: does this environment run Mailpit?
#
# The loop's ENVIRONMENTS/DISABLED filter, not its explicit
# APP override: a forced apply starts the pod but leaves the
# transports off, so nothing reaches an undeclared inbox.

mailpit_available() {
    local env="${KOSMOS_ENV:-local}"
    local app="src/apps/mailpit"

    if [ -f "$app/DISABLED" ]; then
        return 1
    fi
    if [ -f "$app/ENVIRONMENTS" ] && ! grep -qw "$env" "$app/ENVIRONMENTS"; then
        return 1
    fi

    return 0
}
