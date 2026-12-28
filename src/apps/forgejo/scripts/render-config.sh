#!/usr/bin/env bash
# Render app.ini from the committed template; the
# output holds the secrets and the mail transport.
#
# Usage: render-config.sh <output.ini>
set -euo pipefail

TEMPLATE="src/apps/forgejo/config/app.ini.template"
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
MAILER="src/apps/forgejo/config/mailer.ini"
MAILER_INBUXA="src/apps/forgejo/config/mailer-inbuxa.ini"
OUT="${1:-}"

if [ -z "$OUT" ]; then
    echo "render-config.sh needs the output path" >&2
    exit 1
fi

for var in FORGEJO_POSTGRESQL_DATABASE FORGEJO_POSTGRESQL_USERNAME FORGEJO_POSTGRESQL_PASSWORD \
    FORGEJO_SECRET_KEY FORGEJO_INTERNAL_TOKEN FORGEJO_JWT_SECRET FORGEJO_LFS_JWT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

# This hook is run on its own by set-config.sh and by hand, so every secret it
# substitutes into app.ini asks the same rule set-secrets does.
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
for secret in FORGEJO_POSTGRESQL_PASSWORD FORGEJO_INTERNAL_TOKEN \
    FORGEJO_JWT_SECRET FORGEJO_LFS_JWT_SECRET; do
    refuse_template_secret "$secret" || exit 1
done
# The instance key is refused in local too, as set-secrets refuses it: a
# placeholder there is never an intended state.
case "${FORGEJO_SECRET_KEY}" in
    CHANGE_ME*)
        echo "ERROR: FORGEJO_SECRET_KEY still holds its template value; generate one in .env" >&2
        exit 1
        ;;
esac

# Forgejo decodes this as URL-safe base64; '+', '/' and '=' fail at runtime.
for var in FORGEJO_JWT_SECRET FORGEJO_LFS_JWT_SECRET; do
    case "${!var}" in
        *[!A-Za-z0-9_-]*)
            echo "${var} must be URL-safe base64 (no '+', '/' or '=')" >&2
            exit 1
            ;;
    esac
done

if [ ! -f "$TEMPLATE" ]; then
    echo "Missing config template: $TEMPLATE" >&2
    exit 1
fi

# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh

# No transport where no mail server runs, so a pod's message cannot reach a
# real inbox. Local uses the dev inbox, staging and prod submit through Inbuxa.
mailer_file=""
if smtp4dev_available; then
    mailer_file="$MAILER"
elif inbuxa_available; then
    mailer_file="$MAILER_INBUXA"
    if [ -z "${INBUXA_SMTP_PASSWORD:-}" ]; then
        echo "INBUXA_SMTP_PASSWORD must be set in .env" >&2
        exit 1
    fi
    refuse_template_secret INBUXA_SMTP_PASSWORD || exit 1
fi
if [ -n "$mailer_file" ]; then
    if [ ! -f "$mailer_file" ]; then
        echo "Missing mail transport: $mailer_file" >&2
        exit 1
    fi
    notify_mail="ENABLE_NOTIFY_MAIL = true"
    mail_transport=1
else
    notify_mail=""
    mail_transport=0
fi

escape_sed() {
    printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'
}

sed \
    -e "s|__DB_NAME__|$(escape_sed "$FORGEJO_POSTGRESQL_DATABASE")|g" \
    -e "s|__DB_USER__|$(escape_sed "$FORGEJO_POSTGRESQL_USERNAME")|g" \
    -e "s|__DB_PASSWORD__|$(escape_sed "$FORGEJO_POSTGRESQL_PASSWORD")|g" \
    -e "s|__SECRET_KEY__|$(escape_sed "$FORGEJO_SECRET_KEY")|g" \
    -e "s|__INTERNAL_TOKEN__|$(escape_sed "$FORGEJO_INTERNAL_TOKEN")|g" \
    -e "s|__JWT_SECRET__|$(escape_sed "$FORGEJO_JWT_SECRET")|g" \
    -e "s|__LFS_JWT_SECRET__|$(escape_sed "$FORGEJO_LFS_JWT_SECRET")|g" \
    -e "s|__NOTIFY_MAIL_SETTING__|${notify_mail}|g" \
    -e "s|__DOMAIN__|$(escape_sed "$PLATFORM_DOMAIN")|g" \
    "$TEMPLATE" > "$OUT"

if [ "$mail_transport" -eq 1 ]; then
    printf '\n' >> "$OUT"
    if [ "$mailer_file" = "$MAILER" ]; then
        sed -e "s|__DOMAIN__|$(escape_sed "$PLATFORM_DOMAIN")|g" "$MAILER" >> "$OUT"
    else
        sed \
            -e "s|__DOMAIN__|$(escape_sed "$PLATFORM_DOMAIN")|g" \
            -e "s|__SMTP_PASSWORD__|$(escape_sed "$INBUXA_SMTP_PASSWORD")|g" \
            "$mailer_file" >> "$OUT"
    fi
fi
