#!/usr/bin/env bash
# The fence is one operation with one inverse, and what it does has to be seen in
# the calls it makes — a mis-selected tier is invisible to a grep over the source.
# This runs the module against a stubbed kubectl and reads its call log.

set -euo pipefail

fail() {
  echo "DRIVE FENCE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the drive fence"

FENCE="src/scripts/drive-fence.sh"
RESTORE="src/scripts/restore.sh"
BACKUP="src/scripts/backup.sh"
for f in "$FENCE" "$RESTORE" "$BACKUP"; do
  [ -f "$f" ] || fail "missing $f"
done
bash -n "$FENCE" || fail "$FENCE does not parse"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cat >"$work/harness.sh" <<'HARNESS'
# Runs one fence scene against a stubbed kubectl. The scene is the operation to
# perform; the stub answers what the fence asks a cluster and logs every call.
set -uo pipefail

FENCE="$1"
scene="$2"
shift 2

LOG="$(mktemp)"
MAINT="${MAINT_INIT:-disabled}"
DATABASE_CLOSED="${DATABASE_CLOSED:-0}"
DATABASE_ABSENT="${DATABASE_ABSENT:-0}"
CRON_ABSENT="${CRON_ABSENT:-0}"
JOB_CHECK_FAIL="${JOB_CHECK_FAIL:-0}"
DEPLOY_STATE="${DEPLOY_STATE:-present}"   # present | absent | unknown
POD_STATE="${POD_STATE:-present}"         # present | none | error
OCC_FAIL="${OCC_FAIL:-0}"
CRON=/var/spool/cron/crontabs/www-data
CRON_PRESENT=1

kubectl() {
  printf '%s\n' "$*" >>"${LOG}"
  case "$*" in
  *"get deployment/nextcloud"*)
    case "${DEPLOY_STATE}" in
    absent) printf 'Error from server (NotFound): deployments.apps "nextcloud" not found\n' >&2; return 1 ;;
    unknown) printf 'Unable to connect to the server\n' >&2; return 1 ;;
    *) return 0 ;;
    esac
    ;;
  *"get pod"*)
    case "${POD_STATE}" in
    error) printf 'Unable to connect to the server\n' >&2; return 1 ;;
    none) return 0 ;;
    *) printf 'nextcloud-abc' ;;
    esac
    return 0
    ;;
  *"scale "*"--replicas=0"*) POD_STATE=none; return 0 ;;
  *"scale "*"--replicas=1"*) POD_STATE=present; return 0 ;;
  *"maintenance:mode --on"*)
    [ "${OCC_FAIL}" = 0 ] && MAINT="enabled"
    [ "${OCC_FAIL}" = 0 ]
    return
    ;;
  *"maintenance:mode --off"*)
    [ "${OCC_FAIL}" = 0 ] && MAINT="disabled"
    [ "${OCC_FAIL}" = 0 ]
    return
    ;;
  *"maintenance:mode"*)
    [ "${OCC_READ_FAIL:-0}" = 1 ] && return 1
    printf 'Maintenance mode is currently %s\n' "${MAINT}"
    return 0
    ;;
  # The write comes first: its command line also carries "cat " and the path.
  *"sh -c cat >"*) cat >/dev/null; CRON_PRESENT=1; return 0 ;;
  *"cat "*"${CRON}"*)
    if [ "${CRON_ABSENT}" = 1 ]; then
      printf 'cat: %s: No such file or directory\n' "${CRON}" >&2
      return 1
    fi
    if [ "${CRON_PRESENT}" = 1 ] && [ "${CRON_EMPTY:-0}" = 0 ]; then
      printf '*/5 * * * * php -f cron.php\n'
    fi
    return 0
    ;;
  *"rm -f "*"${CRON}"*) CRON_PRESENT=0; return 0 ;;
  *"pgrep -f [c]ron"*)
    [ "${JOB_CHECK_FAIL}" = 1 ] && return 1
    printf 'idle'
    return 0
    ;;
  *"ALLOW_CONNECTIONS false"*) DATABASE_CLOSED=1; return 0 ;;
  *"ALLOW_CONNECTIONS true"*)
    [ "${DB_OPEN_FAIL:-0}" = 1 ] && return 1
    DATABASE_CLOSED=0
    return 0
    ;;
  *"select datallowconn from pg_database"*)
    [ "${DATABASE_ABSENT}" = 1 ] && return 0
    if [ "${DATABASE_CLOSED}" = 1 ]; then printf 'f\n'; else printf 't\n'; fi
    return 0
    ;;
  *"psql"*) return 0 ;;
  *) return 0 ;;
  esac
}
KUBECTL=(kubectl)
TALOS_CLOUD_NAMESPACE=talos-cloud
fail() {
  printf 'FENCE FAILED: %s\n' "$1" >&2
  exit 1
}
# shellcheck source=src/scripts/drive-fence.sh
. "${FENCE}"

case "${scene}" in
up)
  drive_fence_up "$@"
  drive_fence_reconcile_web
  drive_fence_down fatal
  ;;
up-only)
  drive_fence_up "$@"
  ;;
restore-up)
  # The restore's tier sequence: web and worker before the extraction, the web
  # fence re-applied after it, the database closed before the dump, released
  # alone by the partial inverse, then the final inverse. The drive's pod
  # restart and the two worker re-fences between the last two calls are not
  # modelled here.
  # shellcheck disable=SC2086
  drive_fence_up ${RESTORE_ARGV:-}
  drive_fence_reapply_web
  # shellcheck disable=SC2086
  drive_fence_up ${RESTORE_DB_ARGV:-}
  drive_fence_down fatal --partial database
  drive_fence_down fatal
  ;;
up-best-effort)
  # What a failure path does: release what it can, report the rest.
  drive_fence_up "$@"
  drive_fence_down best-effort
  ;;
partial)
  # What the restore does after the dump: one tier released mid-run.
  drive_fence_up "$@"
  drive_fence_down fatal --partial database
  ;;
refence)
  # Fencing a tier twice on the same pod: the second call must not destroy the
  # only crontab copy there is to put back — an empty schedule included.
  CRON_EMPTY=1
  drive_fence_up --database
  drive_fence_up worker
  drive_fence_down fatal
  ;;
stopped)
  # A drive that does not answer at all is stopped, then comes back: the
  # lost-cluster restore, where the pod it was is not the pod it comes back as.
  OCC_FAIL=1
  OCC_READ_FAIL=1
  drive_fence_up "$@"
  OCC_FAIL=0
  OCC_READ_FAIL=0
  drive_fence_down fatal
  ;;
*)
  printf 'unknown scene %s\n' "${scene}" >&2
  exit 1
  ;;
esac
if [ "${CRON_PRESENT}" = 1 ]; then cron=present; else cron=absent; fi
if [ "${DATABASE_CLOSED}" = 1 ]; then db=closed; else db=open; fi
printf 'STATE maint=%s cron=%s db=%s\n' "${MAINT}" "${cron}" "${db}"
printf 'CALLS\n'
cat "${LOG}"
rm -f "${LOG}"
HARNESS

run() { # <scene> [fence args…]
  bash "$work/harness.sh" "$FENCE" "$@"
}

echo "      - checking the restore fences all three writers"
# The argument lists are the restore's own, so a change there is tested here:
# web and worker before the extraction, the database tier before the dump.
restore_argv="$(sed -n 's/^drive_fence_up //p' "$RESTORE" | head -1)"
restore_database_argv="$(sed -n 's/^drive_fence_up //p' "$RESTORE" | sed -n 2p)"
[ -n "$restore_argv" ] ||
  fail "the restore must fence the drive through the shared operation"
[ -n "$restore_database_argv" ] ||
  fail "the restore must fence the database through the shared operation"
out="$(RESTORE_ARGV="${restore_argv}" RESTORE_DB_ARGV="${restore_database_argv}" \
  bash "$work/harness.sh" "$FENCE" restore-up 2>&1)"
for want in "maintenance:mode --on" "-c nextcloud-cron -- cat" "ALLOW_CONNECTIONS false"; do
  grep -Fq -- "$want" <<<"$out" ||
    fail "the restore's fence never reaches '${want}' (argv: ${restore_argv} ${restore_database_argv})"
done
# And the inverse puts all three back: the web fence, the crontab, the database.
for want in "maintenance:mode --off" "cat > ${CRON_FILE:-/var/spool/cron/crontabs/www-data}" "ALLOW_CONNECTIONS true"; do
  grep -Fq -- "$want" <<<"$out" ||
    fail "the inverse never reaches '${want}'"
done
grep -Fq 'STATE maint=disabled cron=present' <<<"$out" ||
  fail "the inverse must leave the drive answering and its worker running"

echo "      - checking a copy does not fence the database"
backup_argv="$(sed -n 's/^drive_fence_up //p' "$BACKUP" | head -1)"
# shellcheck disable=SC2086
out="$(run up $backup_argv)"
grep -Fq 'maintenance:mode --on' <<<"$out" || fail "a backup must fence the web side"
grep -Fq -- '-c nextcloud-cron -- cat' <<<"$out" || fail "a backup must fence its worker"
if grep -Fq 'ALLOW_CONNECTIONS' <<<"$out"; then
  fail "a backup must not close the database: its dump is a snapshot"
fi

echo "      - checking a fence found up is left alone"
out="$(MAINT_INIT=enabled RESTORE_ARGV="${restore_argv}" RESTORE_DB_ARGV="${restore_database_argv}" \
  bash "$work/harness.sh" "$FENCE" restore-up 2>&1)"
if grep -Fq 'maintenance:mode --off' <<<"$out"; then
  fail "a fence this run did not take must not be cleared"
fi
grep -Fq 'STATE maint=enabled' <<<"$out" ||
  fail "the drive's own fence must survive the run"
# The restore replaces config.php with the archive's, which may not carry it: the
# fence found before the run is applied again after the replacement.
grep -Fq 'maintenance:mode --on' <<<"$out" ||
  fail "a fence found up must be put back after the replacement"
grep -Fq 'already in maintenance mode before this run' <<<"$out" ||
  fail "a fence found up must be reported to the operator"

echo "      - checking a stopped drive comes back answering"
# The restored config.php is the archive's, which the backup wrote while fenced:
# starting the pod is not enough, the fence has to be cleared as well.
# shellcheck disable=SC2086
out="$(run stopped $restore_argv 2>&1)"
grep -Fq 'deployment/nextcloud --replicas=0' <<<"$out" ||
  fail "a drive that cannot be fenced must be stopped"
grep -Fq 'deployment/nextcloud --replicas=1' <<<"$out" ||
  fail "the stopped drive must be started again"
# The state was never readable before the run, so it is not this run's to lift;
# once the pod is back up it is read, and left alone.
if grep -Fq 'maintenance:mode --off' <<<"$out"; then
  fail "a state never read must not be cleared"
fi
grep -Fq 'the drive is started again, answering' <<<"$out" ||
  fail "the started drive's state must be reported"

echo "      - checking a read that fails is not read as nothing there"
# A deployment lookup that errors must not be taken for "not deployed", and a pod
# lookup that errors must not be taken for "no pod": either would skip a fence.
# shellcheck disable=SC2086
if out="$(DEPLOY_STATE=unknown bash "$work/harness.sh" "$FENCE" up-only $backup_argv 2>&1)"; then
  fail "an unreadable deployment must fail the run"
fi
grep -Fq 'refusing to fence blind' <<<"$out" ||
  fail "an unreadable deployment must fail closed"
# shellcheck disable=SC2086
if out="$(POD_STATE=error bash "$work/harness.sh" "$FENCE" up-only $backup_argv 2>&1)"; then
  fail "an unreadable pod must fail the run"
fi
grep -Fq 'refusing to fence blind' <<<"$out" ||
  fail "an unreadable pod must fail closed"
# A deployment the API says is absent is a different answer: no fence to take.
# shellcheck disable=SC2086
out="$(DEPLOY_STATE=absent bash "$work/harness.sh" "$FENCE" up-only $backup_argv 2>&1)"
grep -Fq 'the drive is not deployed: no web fence to take' <<<"$out" ||
  fail "an absent deployment must be reported, not failed"

echo "      - checking a deployment with no pod comes back answering"
# The lost-cluster restore: the pod it fences does not exist, so the run owns
# starting it and clearing the fence the archive carries.
# shellcheck disable=SC2086
out="$(POD_STATE=none bash "$work/harness.sh" "$FENCE" up $restore_argv 2>&1)"
grep -Fq 'deployment/nextcloud --replicas=1' <<<"$out" ||
  fail "the run must start the drive it found stopped"
grep -Fq 'maintenance:mode --off' <<<"$out" ||
  fail "the archive's fence must be cleared on the way out"
grep -Fq 'STATE maint=disabled' <<<"$out" ||
  fail "a drive the run started must answer at the end"

echo "      - checking a worker check that cannot run fails the run"
# pgrep's "no match" and a failed exec both exit non-zero: the container answers
# the question, and a failed exec must not read as "no job running".
# shellcheck disable=SC2086
if out="$(JOB_CHECK_FAIL=1 bash "$work/harness.sh" "$FENCE" up $backup_argv 2>&1)"; then
  fail "a job check that cannot run must fail the run"
fi
grep -Fq 'could not ask whether a background job is running' <<<"$out" ||
  fail "an unreadable worker check must fail closed"

echo "      - checking a drive with no schedule is fenced without one"
# An absent crontab is no worker: the contract says it stays absent, not that
# the run cannot fence the drive.
# shellcheck disable=SC2086
out="$(CRON_ABSENT=1 bash "$work/harness.sh" "$FENCE" up $backup_argv 2>&1)"
grep -Fq 'has no cron schedule, and no job running' <<<"$out" ||
  fail "an absent crontab must be reported, not failed"
grep -Fq 'STATE maint=disabled' <<<"$out" ||
  fail "the web fence still has to come back"
# No schedule only stops future launches: a job already running is stopped too.
grep -Fq 'pkill -f cron.php' <<<"$out" ||
  fail "an absent crontab must still stop a job already running"

echo "      - checking a database found closed refuses the run"
# A fence somebody else put up is neither taken over nor unfenced: the operator,
# not this run, decides to reopen it.
# shellcheck disable=SC2086
if out="$(DATABASE_CLOSED=1 bash "$work/harness.sh" "$FENCE" up-only $restore_database_argv 2>&1)"; then
  fail "a database found closed must refuse the run"
fi
grep -Fq 'already closed to connections' <<<"$out" ||
  fail "the refusal must say what to do"
if grep -Fq 'ALLOW_CONNECTIONS' <<<"$out"; then
  fail "a database this run did not close must not be altered"
fi
# The refusal comes before any tier is mutated: the drive is not fenced first.
if grep -Fq 'maintenance:mode --on' <<<"$out"; then
  fail "a refused restore must not have fenced the drive first"
fi

echo "      - checking a partial release releases only its tier"
# The restore releases the database mid-run, before the drive restarts: the web
# and worker fences have to stay up until the very last step.
# shellcheck disable=SC2086
out="$(bash "$work/harness.sh" "$FENCE" partial $restore_database_argv 2>&1)"
if grep -Fq 'maintenance:mode --off' <<<"$out"; then
  fail "a partial release must not lift the web fence"
fi
if grep -Fq 'sh -c cat >' <<<"$out"; then
  fail "a partial release must not put the crontab back"
fi
grep -Fq 'ALLOW_CONNECTIONS true' <<<"$out" ||
  fail "a partial release must release its own tier"
grep -Fq 'STATE maint=enabled' <<<"$out" ||
  fail "the web fence must still be up after a partial release"

echo "      - checking a tier fenced twice keeps its record"
# shellcheck disable=SC2086
out="$(bash "$work/harness.sh" "$FENCE" refence 2>&1)"
grep -Fq 'the drive cron worker is already fenced' <<<"$out" ||
  fail "a second fence of the same pod must change nothing"
grep -Fq 'sh -c cat >' <<<"$out" ||
  fail "the saved crontab must still be there to put back"
grep -Fq 'cron=present' <<<"$out" ||
  fail "the worker must run again after the inverse"

echo "      - checking a database that stays closed keeps the rest fenced"
# The web and worker fences must not be lifted for a drive that would serve
# beside a database that refuses connections.
# shellcheck disable=SC2086
out="$(DB_OPEN_FAIL=1 bash "$work/harness.sh" "$FENCE" up-best-effort $restore_database_argv 2>&1)"
if grep -Fq 'maintenance:mode --off' <<<"$out"; then
  fail "the web fence must stay up while the database is closed"
fi
grep -Fq 'STATE maint=enabled' <<<"$out" ||
  fail "a database that could not be reopened must keep the drive fenced"

echo "      - checking the fence reports a fence it could not clear"
# occ failing leaves the web fence up: the run must say so, and must not report
# success with a drive that answers 503.
# shellcheck disable=SC2086
if out="$(OCC_FAIL=1 bash "$work/harness.sh" "$FENCE" up $restore_argv 2>&1)"; then
  fail "a fence that cannot be cleared must fail the run"
fi
grep -Fq 'started but still in maintenance mode' <<<"$out" ||
  fail "the state left behind must be named"

echo "    - the drive fence is one operation with one inverse"
