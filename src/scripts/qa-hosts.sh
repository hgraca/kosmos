#!/usr/bin/env bash
# The realm URLs a branch instance needs, one per line.
#
#   qa-hosts.sh <admin|login|logout>   slugs on stdin, one per line
#
# Kept out of the seed itself so the empty list — no instance is up — is a case
# something can exercise: a loop whose last command fails takes the whole seed
# with it, silently.
set -euo pipefail
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

kind="${1:-}"
case "$kind" in
    admin | login | logout) ;;
    *)
        echo "usage: qa-hosts.sh <admin|login|logout>" >&2
        exit 2
        ;;
esac

while IFS= read -r slug; do
    [ -n "$slug" ] || continue
    # Both aliases: the ingress serves www as well, and the portal builds its
    # callback from whichever host the person is on.
    for host in "${slug}.${PLATFORM_DOMAIN}" "www.${slug}.${PLATFORM_DOMAIN}"; do
        case "$kind" in
            admin) printf 'https://%s/admin/auth/callback\n' "$host" ;;
            login) printf 'https://%s/login/callback\n' "$host" ;;
            logout) printf 'https://%s/\n' "$host" ;;
        esac
    done
done
