#!/usr/bin/env bash
# Sourced, never executed: the drive's background worker fence.
#
# Nextcloud runs its background jobs as a sidecar (`/cron.sh` → `crond` with
# `*/5 * * * * php -f /var/www/html/cron.php`), and maintenance mode does not stop
# it — that is a web fence. The worker touches the same volume and the same
# database, so a copy taken while it runs is a copy of two different moments, and
# a restore it runs beside is a restore being written to.
#
# The fence has two halves: the crontab is taken away so nothing new is launched
# (crond rescans the directory every minute), and a job that is already running is
# stopped and waited for. It fails closed: an unreadable crontab is not "no
# worker", and a crontab that cannot be put back is reported.
#
# Needs: KUBECTL (array), KOSMOS_NAMESPACE, and `fail` in the caller.

NEXTCLOUD_CRON_FILE=/var/spool/cron/crontabs/www-data
_nextcloud_cron_saved=""
_nextcloud_cron_fenced=no

pause_nextcloud_cron() {
    local err waited=0
    err="$(mktemp)"
    _nextcloud_cron_saved="$(mktemp)"

    if "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud-cron -- \
        cat "$NEXTCLOUD_CRON_FILE" >"$_nextcloud_cron_saved" 2>"$err"; then
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud-cron -- \
            rm -f "$NEXTCLOUD_CRON_FILE" >/dev/null 2>&1 ||
            fail "could not take the drive's crontab away; its worker would keep writing"
        # Recorded now, not after the wait: the crontab is already gone, and a
        # timeout below must still be able to put it back.
        _nextcloud_cron_fenced=yes
        # Nothing new is launched from here on; a job already running is not
        # stopped by that, and it is the one that writes mid-copy.
        "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud-cron -- \
            pkill -f cron.php >/dev/null 2>&1 || true
        while [ "$waited" -lt 60 ] &&
            "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud-cron -- \
                pgrep -f cron.php >/dev/null 2>&1; do
            sleep 1
            waited=$((waited + 1))
        done
        [ "$waited" -lt 60 ] ||
            fail "a background job is still running; it would keep writing during the copy"
        echo "    the drive's cron worker is fenced"
    elif grep -qi "container .*not found\|container not found" "$err"; then
        rm -f "$_nextcloud_cron_saved"
        _nextcloud_cron_saved=""
        echo "    the drive runs no cron worker"
    else
        rm -f "$_nextcloud_cron_saved"
        _nextcloud_cron_saved=""
        fail "could not read the drive's crontab: $(head -1 "$err")"
    fi
    rm -f "$err"
}

# <fatal|best-effort>: the success path must not report a restore or a backup
# while the worker is still fenced; a failure path already has a failure to report.
resume_nextcloud_cron() {
    local mode="${1:-fatal}"
    [ "$_nextcloud_cron_fenced" = yes ] || return 0
    if "${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec -i deployment/nextcloud -c nextcloud-cron -- \
        sh -c "cat > ${NEXTCLOUD_CRON_FILE}" <"$_nextcloud_cron_saved" >/dev/null 2>&1; then
        _nextcloud_cron_fenced=no
        rm -f "$_nextcloud_cron_saved"
        _nextcloud_cron_saved=""
        return 0
    fi
    [ "$mode" = best-effort ] && return 0
    fail "could not put the drive's crontab back; its background jobs are off"
}
