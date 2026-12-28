#!/usr/bin/env bash
# Sourced, never executed: does this environment apply an app?
#
# A DISABLED marker parks an app; ENVIRONMENTS lists the
# environments it runs in. The apply loop, its explicit-APP
# guard and every mail transport ask this one rule.

app_applies() { # <app>
    local env="${TALOS_CLOUD_ENV:-local}"
    local dir="src/apps/$1"

    if [ -f "$dir/DISABLED" ]; then
        return 1
    fi
    if [ -f "$dir/ENVIRONMENTS" ] && ! grep -qw "$env" "$dir/ENVIRONMENTS"; then
        return 1
    fi

    return 0
}

smtp4dev_available() {
    app_applies smtp4dev
}

# The mail server shared environments run instead of the local inbox.
inbuxa_available() {
    app_applies inbuxa
}
