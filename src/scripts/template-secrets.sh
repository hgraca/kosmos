#!/usr/bin/env bash
# Sourced, never executed: is this credential still the template's placeholder?
#
# A `.env.dist` value starts as CHANGE_ME_<name> and is public. Local is one
# developer's cluster and keeps accepting the placeholder for consumer
# credentials; every other environment refuses it before it becomes a role
# password or a Secret a pod reads.
#
# An unset TALOS_CLOUD_ENV means local, as it does in the Makefile and app-applies.
# The admin and superuser passwords keep their own, stricter hooks; this rule
# covers the credentials those hooks did not check.

refuse_template_value() { # <label> <value>
    local label="$1"
    local value="$2"
    case "$value" in
        CHANGE_ME*) ;;
        *) return 0 ;;
    esac
    if [ "${TALOS_CLOUD_ENV:-local}" = "local" ]; then
        return 0
    fi
    echo "ERROR: ${label} still holds its template value" >&2
    return 1
}

refuse_template_secret() { # <VAR_NAME>
    local name="$1"
    refuse_template_value "$name" "${!name:-}"
}

# The same rule over a file a hook copies or loads wholesale: a `.env` read
# straight from disk bypasses whatever the caller put in its environment.
refuse_template_file() { # <file> [label]
    local file="$1" label="${2:-$1}" matches status offenders
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then
        echo "ERROR: ${label} cannot be read" >&2
        return 1
    fi
    # grep exits 1 for "no match" — the clean case; anything higher is a read
    # error and must fail closed rather than read as "nothing found".
    matches="$(grep -E '^[A-Z0-9_]+_(PASSWORD|SECRET|TOKEN|KEY)=CHANGE_ME' "$file")" && status=0 || status=$?
    if [ "$status" -gt 1 ]; then
        echo "ERROR: could not read ${label}" >&2
        return 1
    fi
    if [ "$status" -eq 1 ]; then
        return 0
    fi
    offenders="$(cut -d= -f1 <<<"$matches" | grep -vxE 'EURO_OFFICE_JWT_SECRET|CROWDSEC_BOUNCER_KEY|TALK_SIGNALING_SECRET|TALK_TURN_SECRET|TALK_INTERNAL_SECRET|WHITEBOARD_JWT_SECRET' | sort || true)"
    if [ -z "$offenders" ]; then
        return 0
    fi
    if [ "${TALOS_CLOUD_ENV:-local}" = "local" ]; then
        return 0
    fi
    echo "ERROR: ${label} still holds template credentials: $(tr '\n' ' ' <<<"$offenders")" >&2
    return 1
}
