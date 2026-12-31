#!/usr/bin/env bash
# requires-cluster: backs up and restores the live Nextcloud volume
# The cluster is disposable and its data is not. A backup nobody has restored is a
# hope, so this exercises the round trip rather than asserting that a script
# exists — and it starts two copies at once, because the defect sixteen review
# rounds kept finding was two runs trampling each other's fence.

set -euo pipefail

fail() {
  echo "BACKUP/RESTORE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the backup and restore path"

BACKUP="src/scripts/backup.sh"
RESTORE="src/scripts/restore.sh"
FENCE="src/scripts/drive-fence.sh"
LOCK="src/scripts/lease-lock.sh"
GARAGE_STORE="src/scripts/garage-store.sh"
GATEWAY_STORE="src/scripts/s3-gateway-store.sh"

for f in "$BACKUP" "$RESTORE" "$FENCE" "$LOCK" "$GARAGE_STORE" "$GATEWAY_STORE" Makefile; do
  [ -f "$f" ] || fail "missing $f"
done
for f in "$BACKUP" "$RESTORE"; do
  [ -x "$f" ] || fail "$f must be executable"
done
for f in "$BACKUP" "$RESTORE" "$FENCE" "$LOCK" "$GARAGE_STORE" "$GATEWAY_STORE"; do
  bash -n "$f" || fail "$f does not parse"
done

echo "      - checking the targets exist and restore demands its input"
for target in backup restore; do
  if ! grep -Eq "^${target}:" Makefile; then
    fail "the Makefile must expose a $target target"
  fi
done
if ! grep -Fq 'BACKUP is required' Makefile; then
  fail "restore must refuse to run without a named backup rather than guess one"
fi
# A restore that silently defaulted would be the worst outcome of the two.
if out="$(make restore 2>&1)"; then
  fail "make restore with no BACKUP must fail"
fi
case "$out" in
  *"BACKUP is required"*) ;;
  *) fail "make restore must say why it refused, observed: ${out:0:80}" ;;
esac

echo "      - checking one run at a time, taken before anything is read"
for script in "$BACKUP" "$RESTORE"; do
  grep -Fq 'lease-lock.sh' "$script" ||
    fail "$(basename "$script") must take its lease from the shared lock"
  # A backup and a restore fence the same drive: they cannot hold different locks.
  grep -Fq 'LEASE_NAME=platform-lock' "$script" ||
    fail "$(basename "$script") must contend for the one backup lock"
  grep -Fq 'lease_lock_acquire' "$script" ||
    fail "$(basename "$script") must acquire the lock"
done
# One lock for every writer: a seed pass must not write while a backup dumps or
# a restore replaces the data.
for f in src/scripts/seed-platform.sh "$BACKUP" "$RESTORE"; do
  grep -Fq 'platform-lock' "$f" ||
    fail "$(basename "$f") must contend for the one platform lock"
done
# A lock is not handed on while a fence it took is still up: the next run would
# start beside it.
grep -Fq 'drive_fence_held' "$BACKUP" ||
  fail "a backup must keep the lock while a fence it took remains"
# An in-flight background job is a fence of its own: there is no crontab to put
# back, only a writer to wait out, and it must keep the lock too.
grep -Fq 'DRIVE_FENCE_JOB_RUNNING' "$FENCE" ||
  fail "a job still running must be a held fence"
[ "$(grep -c 'LEASE_HOLD=yes' "$RESTORE")" -ge 3 ] ||
  fail "every path that leaves a fence must keep the lock"
# A run that lost the lease to another one must leave the fences alone: they may
# be the new holder's.
for script in "$BACKUP" "$RESTORE"; do
  grep -Fq 'LEASE_LOST' "$script" ||
    fail "$(basename "$script") must not clear a fence after losing the lease"
done
# A database somebody else closed refuses the restore before anything is
# stopped: a refusal must leave the platform as it was found.
check_line="$(grep -n 'drive_fence_check_database' "$RESTORE" | head -1 | cut -d: -f1)"
suspend_line="$(grep -n '^suspend_seeder$' "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$check_line" ] && [ -n "$suspend_line" ] && [ "$check_line" -lt "$suspend_line" ] ||
  fail "the database must be checked before the writers are stopped"
backup_lock_line="$(grep -nF 'lease_lock_acquire' "$BACKUP" | head -1 | cut -d: -f1)"
backup_first_line="$(grep -nF 'rollout status statefulset/postgresql' "$BACKUP" | head -1 | cut -d: -f1)"
[ -n "$backup_lock_line" ] && [ -n "$backup_first_line" ] &&
  [ "$backup_lock_line" -lt "$backup_first_line" ] ||
  fail "the backup must take the lock before it reads the cluster"
restore_lock_line="$(grep -nF 'lease_lock_acquire' "$RESTORE" | head -1 | cut -d: -f1)"
restore_first_line="$(grep -n '^suspend_seeder$' "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$restore_lock_line" ] && [ -n "$restore_first_line" ] &&
  [ "$restore_lock_line" -lt "$restore_first_line" ] ||
  fail "the restore must take the lock before it stops anything"

echo "      - checking the fence is one operation with one inverse"
grep -Fq 'drive_fence_up()' "$FENCE" || fail "the fence must be one named operation"
grep -Fq 'drive_fence_down()' "$FENCE" || fail "the fence must have one inverse"
for script in "$BACKUP" "$RESTORE"; do
  grep -Fq 'drive_fence_up' "$script" ||
    fail "$(basename "$script") must fence through the shared operation"
  grep -Fq 'drive_fence_down' "$script" ||
    fail "$(basename "$script") must release through the shared inverse"
  # A caller with its own copy of the mechanics is the second copy of the defect.
  if grep -qE 'maintenance:mode|ALLOW_CONNECTIONS|pg_terminate_backend|pause_nextcloud_cron' "$script"; then
    fail "$(basename "$script") must not keep its own copy of the fence"
  fi
done
# The record is what makes the inverse safe: a fence found up is not this run's to
# lift, and an absent crontab is not a crontab to put back.
for marker in DRIVE_FENCE_RECORDED DRIVE_FENCE_WEB_FOUND DRIVE_FENCE_WORKER_TAKEN DRIVE_FENCE_DB_CLOSED; do
  grep -Fq "$marker" "$FENCE" || fail "the fence must record what it found: $marker"
done
grep -Fq 'DRIVE_FENCE_WORKER_TAKEN=yes' "$FENCE" ||
  fail "the fence is recorded before the wait, or a timeout strands the crontab"
grep -Fq 'could not read the drive' "$FENCE" ||
  fail "an unreadable fence state must fail, not read as no fence"
grep -Fq 'DRIVE_FENCE_WEB_FOUND}" = enabled' "$FENCE" ||
  fail "a fence found up is reported, not cleared"
grep -Fq 'the drive was already in maintenance mode before this run' "$FENCE" ||
  fail "a drive fenced before the run must be reported to the operator"
# A run that leaves a fence up is a failed run, not a quiet one.
grep -Fq 'this run left a fence up' "$FENCE" ||
  fail "a run that cannot put its fence back must fail"
grep -Fq 'still in maintenance mode from this run' "$FENCE" ||
  fail "a drive left in maintenance mode must be reported"
grep -Fq 'still closed to connections by this run' "$FENCE" ||
  fail "a database left closed to connections must be reported"
grep -Fq 'still fenced by this run' "$FENCE" ||
  fail "a worker left fenced must be reported"

echo "      - checking the drive is fenced in place, not stopped for the copy"
# The first design stopped the drive: an outage per backup, and on a cluster that
# runs a locally-built image a chance the node evicts it while nothing runs it.
if grep -qE 'scale .*nextcloud --replicas=0' "$BACKUP"; then
  fail "a backup may not stop the drive"
fi
grep -Fq 'maintenance:mode --on' "$FENCE" || fail "the web fence is maintenance mode"
# Maintenance mode does not reach the worker: its crontab is taken and put back.
grep -Fq 'DRIVE_CRON_FILE' "$FENCE" || fail "the fence must name the crontab it removes"
grep -Fq 'pkill -f cron.php' "$FENCE" || fail "the fence must stop a job that is already running"
grep -Fq "could not put the drive's crontab back" "$FENCE" ||
  fail "a crontab that cannot be restored must be reported"
# A copy is a snapshot: it needs no database fence. A restore replaces the
# database, and a `DROP DATABASE` needs every session gone.
if grep -Fq 'ALLOW_CONNECTIONS false' "$BACKUP"; then
  fail "a backup must not close the drive's database: the dump is a snapshot"
fi
grep -Fq -- '--database' "$RESTORE" || fail "the restore must fence the database with the drive"
# Nextcloud's `occ` needs the database (it loads the app config from it), and
# the extraction re-applies the web fence through it: closing the database
# before that made the re-fence fail, so the tier goes on only before the dump.
if grep -Fq 'drive_fence_up --database --allow-stop' "$RESTORE"; then
  fail "the restore must not close the drive's database before the extraction and its web re-fence"
fi
reapply_web_line="$(grep -n 'drive_fence_reapply_web' "$RESTORE" | head -1 | cut -d: -f1)"
database_tier_line="$(grep -n 'drive_fence_up --database' "$RESTORE" | head -1 | cut -d: -f1)"
dump_section_line="$(grep -nE "^printf '==> Postgres" "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$reapply_web_line" ] && [ -n "$database_tier_line" ] && [ -n "$dump_section_line" ] &&
  [ "$reapply_web_line" -lt "$database_tier_line" ] && [ "$database_tier_line" -lt "$dump_section_line" ] ||
  fail "the database tier must close after the web fence is re-applied and before the dump"
# What that flag selects is proved in drive-fence-test.sh, against a stub: a grep
# cannot tell "all three tiers" from "the database alone".
[ -f tests/Integration/src/scripts/drive-fence-test.sh ] ||
  fail "the fence's behaviour must be tested against a stub cluster"
grep -Fq 'ALLOW_CONNECTIONS false' "$FENCE" || fail "the database fence is in the one operation"
grep -Fq 'pg_terminate_backend' "$FENCE" || fail "ending the sessions is part of the fence"
# Ending them is not enough: the drive's cron sidecar retries every five minutes.
grep -Fq 'could not close the drive' "$FENCE" || fail "the database fence must fail the run when it cannot be set"
# The drive must not restart on a database that refuses connections.
grep -Fq 'drive_fence_down fatal --partial database' "$RESTORE" ||
  fail "the database fence must come back before the drive restarts"
# The archive carries the fence the backup wrote, so the last step releases what
# this run took: a restore that does not is a drive answering 503.
grep -qE '^drive_fence_down fatal$' "$RESTORE" ||
  fail "the restore must end by putting its fence back"
# The fences come down before the writers start: a pod started beside a closed
# database serves errors, and the reopen is the step that can fail.
fence_line="$(grep -n 'drive_fence_down best-effort' "$RESTORE" | head -1 | cut -d: -f1)"
writers_line="$(grep -n 'deployment/keycloak deployment/forgejo deployment/nextcloud' "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$fence_line" ] && [ -n "$writers_line" ] && [ "$fence_line" -lt "$writers_line" ] ||
  fail "a pre-write failure must release its fences before starting the writers"
# The old pod's crontab record goes before the fresh pod is fenced: the crontab
# went with the pod, and a record for it would fail the last step.
forget_line="$(grep -n 'drive_fence_forget_worker' "$RESTORE" | tail -1 | cut -d: -f1)"
refence_line="$(grep -n 'drive_fence_up worker' "$RESTORE" | tail -1 | cut -d: -f1)"
[ -n "$forget_line" ] && [ -n "$refence_line" ] && [ "$forget_line" -lt "$refence_line" ] ||
  fail "the worker record must be forgotten before the fresh pod is fenced"

echo "      - checking every branch knows whose fence it is holding"
# No writing: the cluster goes back to exactly what it was.
grep -Fq 'drive_fence_down best-effort' "$RESTORE" ||
  fail "a restore that wrote nothing must put its fence back"
# Written: it stays down on purpose, and the run says so.
grep -Fq 'The restore failed after data was written' "$RESTORE" ||
  fail "a post-write failure must say what it left behind"
grep -Fq 'the writers stay stopped' "$RESTORE" ||
  fail "a failure after data was written must not start the platform again"
# And no writer may survive that: one this run had already restarted is stopped
# too, or the state the run advertises is a lie.
grep -Fq 'for workload in deployment/keycloak deployment/forgejo deployment/nextcloud' "$RESTORE" ||
  fail "a post-write failure must stop every writer, not only the drive"
# The crontab goes with the pod it was taken from; the next start writes a fresh
# one, and the fences that stay up are reported.
grep -Fq 'drive_fence_forget_worker' "$RESTORE" ||
  fail "a post-write failure must not put a crontab back into a pod it stopped"
grep -Fq 'drive_fence_report best-effort' "$RESTORE" ||
  fail "a post-write failure must report the fences it leaves up"
for workload in keycloak forgejo sites sites-sync sites-sessions; do
  grep -Fq "deployment/${workload}" "$RESTORE" ||
    fail "a failed restore must put deployment/${workload} back, not leave it stopped"
done
grep -Fq 'delete pod -l app.kubernetes.io/name=nextcloud' "$RESTORE" ||
  fail "the drive comes back last, through a fresh pod"
grep -Fq 'the drive did not come back on the restored files' "$RESTORE" ||
  fail "the drive must prove it starts on the restored files"
grep -Fq 'rollout status' "$RESTORE" || fail "the restart phase must wait for the writers"
grep -Fq 'refusing to restore under a writer' "$RESTORE" ||
  fail "the restore must fail when a writer does not stop"
grep -Fq 'for writer in forgejo keycloak sites sites-sync sites-sessions' "$RESTORE" ||
  fail "every stopped writer must be waited for, not just the one with a volume"
# The one place a restore stops the drive is the lost-cluster path, where the
# drive has no pod to extract through at all — and only after that state is read.
fallback_line="$(grep -n 'ready_replicas:-0' "$RESTORE" | head -1 | cut -d: -f1)"
if [ -n "$fallback_line" ]; then
  tail -n +"$fallback_line" "$RESTORE" | grep -Fq 'scale deployment/nextcloud --replicas=0' ||
    fail "the lost-cluster path must be able to stop the drive"
fi
# A CronJob has no replicas: `scale` answers "not scalable" and the seeder keeps
# writing to the database the dump is about to replace.
if grep -qE 'scale cronjob/seeder' "$RESTORE"; then
  fail "the seeder must be suspended, not scaled"
fi
grep -Fq "patch cronjob/seeder" "$RESTORE" || fail "the restore must suspend the seeder"
# A seeder lookup that errors is not "no seeder": the restore would replace the
# database under it.
grep -Fq 'refusing to restore under it' "$RESTORE" ||
  fail "an unreadable seeder must stop the restore"
# A destination that already holds a backup is refused, not overwritten.
grep -Fq 'the destination already holds files' "$BACKUP" ||
  fail "a backup must not overwrite an existing destination"
# What a workload was is what it goes back to, and a seeder already suspended
# stays suspended.
grep -Fq 'WRITER_REPLICAS' "$RESTORE" ||
  fail "the cleanup must put back the scale it found"
grep -Fq 'SEEDER_WAS_SUSPENDED' "$RESTORE" ||
  fail "the cleanup must not resume a seeder it did not suspend"
# A failure between suspending the seeder and stopping a writer must still put
# it back: the resume sits beside the writers-stopped branch, not inside it.
seeder_resume_line="$(grep -n 'if \[ "${SEEDER_SUSPENDED}" = yes \] && \[ "${SEEDER_WAS_SUSPENDED}" = no \]; then' "$RESTORE" | head -1 | cut -d: -f1)"
writers_if_line="$(grep -n 'if \[ "${WRITERS_STOPPED}" = yes \]; then' "$RESTORE" | head -1 | cut -d: -f1)"
writers_close_line="$(awk -v start="${writers_if_line:-0}" 'NR > start && $0 == "            fi" { print NR; exit }' "$RESTORE")"
[ -n "${writers_if_line}" ] && [ -n "${writers_close_line}" ] && [ -n "${seeder_resume_line}" ] &&
  [ "${writers_if_line}" -lt "${writers_close_line}" ] && [ "${writers_close_line}" -lt "${seeder_resume_line}" ] ||
  fail "the seeder resume must not be gated on writers having been stopped"
# The writers come back only when every fence this run took is gone.
grep -Fq 'drive_fence_held' "$RESTORE" ||
  fail "a failure path must keep its writers stopped while a fence remains"
# A database somebody else closed is refused before the run touches anything.
grep -Fq 'already closed to connections' "$FENCE" ||
  fail "a database found closed must be refused, not taken over"
# The helper pods are named for this run, so even a lost lease can clean up
# after itself without touching another run's.
grep -Fq 'HELPER_SUFFIX' "$RESTORE" ||
  fail "the helper pods must carry a name only this run owns"
grep -Fq 'forgejo-restore-${HELPER_SUFFIX}' "$RESTORE" ||
  fail "the helper pods must be created under this run's own name"
grep -Fq 'delete pod "${helper}"' "$RESTORE" ||
  fail "the helper cleanup must delete by that name"
# A pod scaled to zero keeps writing until it is gone, and the lock must not pass
# to the next run before that.
grep -Fq 'wait --for=delete pod' "$RESTORE" ||
  fail "a stopped drive must be waited for before the lock is released"
# Completed Job pods share the app label
# and are never deleted; skip them.
delete_waits="$(grep -Fc 'wait --for=delete pod' "$RESTORE")"
selected_waits="$(grep -Fc -- '--field-selector=status.phase!=Succeeded,status.phase!=Failed' "$RESTORE")"
[ "${delete_waits}" -gt 0 ] && [ "${delete_waits}" -eq "${selected_waits}" ] ||
  fail "every label-based pod wait must exclude completed and failed Job pods"
# The replacement pod is fenced before its rollout, not after: the database is
# already open and its cron must not write to it.
refence_line="$(grep -n 'drive_fence_up worker' "$RESTORE" | tail -1 | cut -d: -f1)"
drive_rollout_line="$(grep -n 'rollout status deployment/nextcloud' "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$refence_line" ] && [ -n "$drive_rollout_line" ] && [ "$refence_line" -lt "$drive_rollout_line" ] ||
  fail "the replacement worker must be fenced before its rollout"
resume_line="$(grep -n 'resume_seeder' "$RESTORE" | tail -1 | cut -d: -f1)"
rollout_line="$(grep -n 'rollout status' "$RESTORE" | tail -1 | cut -d: -f1)"
[ -n "$resume_line" ] && [ -n "$rollout_line" ] && [ "$resume_line" -gt "$rollout_line" ] ||
  fail "the seeder must resume only after the rollout checks"

echo "      - checking Argo CD's self-heal cannot restart a stopped writer"
# Self-heal puts a writer scaled to 0 back to its manifest scale within minutes:
# both runs add a deny sync window on the project first and remove it when they
# let the lock go, and a run that leaves the platform held keeps its window.
SYNC_HELPER="src/scripts/gitops-sync.sh"
[ -f "$SYNC_HELPER" ] || fail "missing $SYNC_HELPER"
bash -n "$SYNC_HELPER" || fail "$SYNC_HELPER does not parse"
for script in "$BACKUP" "$RESTORE"; do
  grep -Fq '. src/scripts/gitops-sync.sh' "$script" ||
    fail "$(basename "$script") must source the Argo CD sync pause"
  grep -Fq 'gitops_sync_pause' "$script" ||
    fail "$(basename "$script") must pause Argo CD's auto-sync before stopping a writer"
  grep -Fq 'gitops_sync_resume' "$script" ||
    fail "$(basename "$script") must remove its sync window when it releases the lock"
  grep -Fq 'gitops_sync_held_note' "$script" ||
    fail "$(basename "$script") must keep its sync window while the platform is held"
done
restore_pause_line="$(grep -n 'gitops_sync_pause' "$RESTORE" | head -1 | cut -d: -f1)"
restore_suspend_line="$(grep -n '^suspend_seeder$' "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$restore_pause_line" ] && [ -n "$restore_suspend_line" ] &&
  [ "$restore_pause_line" -lt "$restore_suspend_line" ] ||
  fail "the restore must pause Argo CD before it suspends the seeder or stops a writer"
backup_pause_line="$(grep -n 'gitops_sync_pause' "$BACKUP" | head -1 | cut -d: -f1)"
backup_fence_line="$(grep -n 'drive_fence_up --require-pod' "$BACKUP" | head -1 | cut -d: -f1)"
[ -n "$backup_pause_line" ] && [ -n "$backup_fence_line" ] &&
  [ "$backup_pause_line" -lt "$backup_fence_line" ] ||
  fail "the backup must pause Argo CD before it fences the drive or stops a store"
restore_resume_line="$(grep -n 'gitops_sync_resume' "$RESTORE" | tail -1 | cut -d: -f1)"
restore_unlock_line="$(grep -n '^lease_lock_cleanup' "$RESTORE" | tail -1 | cut -d: -f1)"
[ -n "$restore_resume_line" ] && [ -n "$restore_unlock_line" ] &&
  [ "$restore_resume_line" -lt "$restore_unlock_line" ] ||
  fail "the restore must resume Argo CD before it lets the platform lock go"
backup_resume_line="$(grep -n 'gitops_sync_resume' "$BACKUP" | tail -1 | cut -d: -f1)"
backup_unlock_line="$(grep -n '^lease_lock_cleanup' "$BACKUP" | tail -1 | cut -d: -f1)"
[ -n "$backup_resume_line" ] && [ -n "$backup_unlock_line" ] &&
  [ "$backup_resume_line" -lt "$backup_unlock_line" ] ||
  fail "the backup must resume Argo CD before it lets the platform lock go"

echo "      - checking every database owner stops before the dump is restored"
# `pg_dumpall --clean` drops and recreates every database: a session left open
# makes the restore fail on DROP DATABASE. EuroOffice holds `eurooffice`.
grep -Fq 'for database_client in deployment/euro-office; do' "$RESTORE" ||
  fail "the restore must stop deployment/euro-office before the dump drops its database"
[ "$(grep -Fc '"${writer}" = "euro-office"' "$RESTORE")" -eq 2 ] &&
  grep -Fq 'euro_office_deployed=1' "$RESTORE" ||
  fail "both euro-office waits must skip the deployment when it is absent"
[ "$(grep -Fc 'inbuxa euro-office; do' "$RESTORE")" -eq 2 ] ||
  fail "the restore must wait for euro-office to stop with the other writers, in both wait lists"
grep -A1 -F 'statefulset/garage deployment/s3-gateway deployment/inbuxa \' "$RESTORE" |
  grep -Fq 'deployment/euro-office; do' ||
  fail "a failed restore must stop euro-office with the other writers"
grep -Fq 'deployment/forgejo deployment/keycloak deployment/euro-office; do' "$RESTORE" ||
  fail "the restore must bring euro-office back with the other writers"
grep -Fq 'could not ask whether ${database_client} is deployed' "$RESTORE" ||
  fail "an unreadable euro-office lookup must fail closed, not skip stopping it"

echo "      - checking a damaged backup is refused, not restored"
grep -Fq 'the backup is incomplete' "$RESTORE" ||
  fail "a missing archive beside a deployed drive must fail"
grep -Fq 'the backup is damaged, not old' "$RESTORE" ||
  fail "an empty archive must fail as damaged"
# `pg_dumpall --clean` emits `DROP ROLE postgres`, and a session cannot drop the
# role it is connected as: ON_ERROR_STOP would abort the restore on it.
grep -Fq "CREATE ROLE postgres;" "$RESTORE" ||
  fail "the restore must drop that line, or it stops on the superuser"
# Once data has been written, a failure must leave the platform stopped.
[ "$(grep -c 'restore_written=1' "$RESTORE")" -ge 2 ] ||
  fail "each extraction must mark that data is about to be written"
grep -B1 -A1 'restore_written=1' "$RESTORE" | grep -Fq 'exec -i' ||
  fail "the marker must sit beside the extraction it guards"
grep -A3 'restore_written=1' "$RESTORE" | grep -Fq -- '-f /tmp/restore.dump' ||
  fail "the database restore must mark data written before the dump is applied"
grep -Fq 'trap - EXIT' "$RESTORE" || fail "a successful restore must disarm the failure trap"

echo "      - checking the archive is extracted where the chart allows"
# A cleanup that fails must stop the extraction, or the archive lands on stale
# files and the step still reports success.
if grep -Fq -- "-exec rm -rf -- {} + 2>/dev/null" "$RESTORE"; then
  fail "the extraction's cleanup must not swallow its own failure"
fi
grep -Fq "sh -ec 'cd /var/www/html && find data custom_apps themes" "$RESTORE" ||
  fail "the extraction clears the subtrees that are wholly the drive's, and nothing else"
# `config` carries the chart's own file mounts, and removing inside it answers
# EBUSY — after `data` and `custom_apps` have already been emptied.
while read -r cleared; do
  [ "$cleared" = "data custom_apps themes" ] ||
    fail "an extraction clears '${cleared}'; config is the chart's, and clearing it answers EBUSY"
done < <(grep -oE 'find [a-z_ ]+ -mindepth' "$RESTORE" | sed 's/^find //; s/ -mindepth$//')
grep -Fq -- "--exclude=\"config/*\"" "$RESTORE" ||
  fail "the extraction must exclude config from the wholesale pass"
grep -Fq 'tar xzf /tmp/nextcloud-data.tar -C /var/www/html config/config.php' "$RESTORE" ||
  fail "the instance's own config.php must come back, and only it"
# The pod runs two containers; an exec that does not name one picks the first.
grep -Fq -- '-c nextcloud' "$BACKUP" ||
  fail "the backup must name the container it copies"
grep -Fq 'DRIVE_APP_CONTAINER=nextcloud' "$FENCE" ||
  fail "the fence must name the container it fences"
grep -Fq 'DRIVE_CRON_CONTAINER=nextcloud-cron' "$FENCE" ||
  fail "the worker fence must name the cron container"
# One pinned reference, used by the pod as well as by --image.
if grep -Fq '"image":"busybox"' "$BACKUP" "$RESTORE"; then
  fail "the helper containers must carry the pinned reference, not a mutable tag"
fi

echo "      - checking Garage's volumes travel with the drive"
# The drive's files live in Garage now, so a backup that copies Nextcloud but not
# Garage loses every uploaded file. Both volumes are archived while the store is
# stopped, through a helper that mounts the same claims, and put back the same way.
grep -Fq 'garage-store.sh' "$BACKUP" ||
  fail "a backup must take Garage's volumes through the shared store operations"
grep -Fq 'garage-store.sh' "$RESTORE" ||
  fail "a restore must put Garage's volumes back through the shared store operations"
grep -Fq 'garage_stop' "$BACKUP" || fail "the backup must stop Garage before copying its volumes"
grep -Fq 'garage_volume_pod_start' "$BACKUP" || fail "the backup must copy through a helper pod"
grep -Fq 'garage-data.tar' "$BACKUP" || fail "the backup must write garage-data.tar"
grep -Fq 'garage_start' "$BACKUP" || fail "the backup must restart Garage after copying it"
grep -Fq 's3_gateway_stop' "$BACKUP" || fail "the backup must stop the S3 gateway before copying its state"
grep -Fq 's3-gateway-state.tar' "$BACKUP" || fail "the backup must write s3-gateway-state.tar"
grep -Fq 's3-gateway-secrets.json' "$BACKUP" || fail "the backup must export the gateway and member Secrets"
grep -Fq 's3_gateway_volume_pod_start' "$BACKUP" || fail "the backup must copy the gateway state through a helper pod"
grep -Fq 's3_gateway_start' "$BACKUP" || fail "the backup must restart the S3 gateway after copying its state"
grep -Fq 'scaled to 0; start it before copying it' "$GATEWAY_STORE" ||
  fail "a gateway already stopped with no record must fail the backup, not skip its state"
grep -Fq 'garage: the garage-meta-pvc and garage-data-pvc volumes' "$BACKUP" ||
  fail "the MANIFEST must name Garage's volumes"
grep -Fq 'garage_volume_pod_delete' "$BACKUP" ||
  fail "the backup must remove its helper pod"
grep -Fq 'GARAGE_HELPER_POD' "$BACKUP" ||
  fail "a failed backup must clean up its Garage helper pod"
# The store operations must be one implementation used by both scripts.
for fn in 'garage_stop()' 'garage_start()' 'garage_volume_pod_start()' 'garage_volume_pod_delete()' 'garage_wait_ready()'; do
  grep -Fq "$fn" "$GARAGE_STORE" || fail "garage-store.sh must define $fn"
done
grep -Fq 'statefulset/garage' "$GARAGE_STORE" ||
  fail "Garage is a StatefulSet; its volumes are only free once it stops"
grep -Fq 'claimName' "$GARAGE_STORE" || fail "the helper mounts the two Garage claims"
for claim in garage-meta-pvc garage-data-pvc; do
  grep -Fq "$claim" "$GARAGE_STORE" || fail "the helper must mount $claim"
done
grep -Fq 'wait --for=delete' "$GARAGE_STORE" ||
  fail "a stopped Garage must be waited for before its claims are mounted"
grep -Fq 'GARAGE_STATEFULSET="statefulset/garage"' "$GARAGE_STORE" ||
  fail "the shared store operations must name the Garage StatefulSet"
grep -Fq 'rollout status' "$GARAGE_STORE" ||
  fail "Garage must be ready again before the platform serves"
if ! grep -Eq 'busybox:1\.[0-9]+@sha256:[0-9a-f]{64}' src/apps/garage/k8s/garage.yaml; then
  fail "the Garage manifest must pin a busybox digest"
fi
grep -Fq 'src/apps/garage/k8s/garage.yaml' "$GARAGE_STORE" ||
  fail "the helper image must come from the Garage manifest"
grep -Fq 'grep -oE' "$GARAGE_STORE" ||
  fail "the helper image must be extracted from the manifest"
if grep -Fq 'GARAGE_HELPER_IMAGE="${GARAGE_HELPER_IMAGE' "$GARAGE_STORE"; then
  fail "the helper image must not be overridable from the environment"
fi
if grep -Fq '"image":"busybox"' "$GARAGE_STORE"; then
  fail "the helper must carry the pinned reference, not a mutable tag"
fi
# The restore must check the archive exists, fence Garage with the other writers,
# restore its volumes through a helper, and bring it back before the drive.
grep -Fq 'garage-data.tar' "$RESTORE" || fail "the restore must read garage-data.tar"
grep -Fq 's3-gateway-state.tar' "$RESTORE" || fail "the restore must read s3-gateway-state.tar"
grep -Fq 's3-gateway-restore-${HELPER_SUFFIX}' "$RESTORE" ||
  fail "the restore helper pod must carry this run's name"
grep -Fq 'deployment/s3-gateway' "$RESTORE" ||
  fail "the gateway must stop with the other writers on a failed restore"
grep -Fq 's3-gateway-secrets.json' "$RESTORE" || fail "the restore must reapply the S3 gateway secrets"
grep -Fq 'garage-data.tar is missing but Garage is deployed' "$RESTORE" ||
  fail "a deployed Garage with no archive is an incomplete backup"
grep -Fq 'garage-data.tar is empty: the backup is damaged, not old' "$RESTORE" ||
  fail "an empty Garage archive must fail as damaged"
grep -Fq 'statefulset/garage' "$RESTORE" ||
  fail "the restore must stop and restart Garage with the other writers"
grep -Fq 'garage-restore-${HELPER_SUFFIX}' "$RESTORE" ||
  fail "the restore helper pod must carry this run's name"
grep -Fq 'deployment/sites-storage' "$RESTORE" ||
  fail "the storage service must stop with the store it administers"
grep -Fq 'deployment/sites-importer' "$RESTORE" ||
  fail "the importer must stop with the gateway it writes through"
grep -Fq 's3_gateway_stop_record_get' "$RESTORE" ||
  fail "the restore must read the S3 gateway stop record when it sits at 0"
grep -Fq 's3_gateway_stop_record_clear' "$RESTORE" ||
  fail "a successful restore must clear the S3 gateway stop record"
grep -Fq 'deployment/garage-webui' "$RESTORE" ||
  fail "Garage's console must stop before restore and restart after it"
grep -Fq 'could not ask whether ${workload} is deployed' "$RESTORE" ||
  fail "a failed client lookup must fail closed, not skip stopping the client"
garage_clients_line="$(grep -n 'deployment/sites-storage' "$RESTORE" | head -1 | cut -d: -f1)"
webui_line="$(grep -n 'deployment/garage-webui' "$RESTORE" | head -1 | cut -d: -f1)"
garage_stop_line="$(grep -n 'stopped_workloads+=(statefulset/garage)' "$RESTORE" | head -1 | cut -d: -f1)"
[ -n "$garage_clients_line" ] && [ -n "$webui_line" ] && [ -n "$garage_stop_line" ] &&
  [ "$garage_clients_line" -lt "$garage_stop_line" ] && [ "$webui_line" -lt "$garage_stop_line" ] ||
  fail "Garage's clients must stop before Garage itself"
grep -Fq 'scale "$workload" --replicas="${saved}"' "$RESTORE" ||
  fail "Garage's clients must come back at their saved scale"
grep -Fq 'chown -R 1000:1000 /var/lib/garage' "$RESTORE" ||
  fail "the restored Garage volumes must belong to the Garage user"
grep -Fq 'garage_start' "$RESTORE" ||
  fail "the restore must start Garage through the shared store helper"
if grep -Fq 'scale statefulset/garage --replicas=1' "$RESTORE"; then
  fail "the restore must preserve Garage's recorded scale"
fi
grep -Fq 'GARAGE_FOUND_REPLICAS' "$RESTORE" ||
  fail "the restore must read and keep Garage's recorded scale"
grep -Fq 'garage_stop_record_set "${GARAGE_FOUND_REPLICAS}"' "$RESTORE" ||
  fail "a failed restore must record Garage's scale before scaling it down"
grep -Fq 'leaving it running so the next run can recover it' "$RESTORE" ||
  fail "Garage must stay running when its stop record cannot be written"
grep -Fq 'could not read the Garage stop record; refusing to guess its scale' "$RESTORE" ||
  fail "a failed stop-record read must abort, not count as an intentional stop"
if grep -Fq 'rollout status statefulset/garage' "$RESTORE"; then
  fail "the restore must not keep its own copy of the Garage readiness wait"
fi
grep -Fq 'GARAGE_STOP_ANNOTATION="talos-cloud.local/garage-stopped-scale"' "$GARAGE_STORE" ||
  fail "a stop must record the pre-stop scale on the Garage StatefulSet"
grep -Fq 'garage_stop_record_set' "$GARAGE_STORE" ||
  fail "the stop must be recorded before Garage is scaled down"
grep -Fq 'garage_stop_record_set' "$RESTORE" ||
  fail "the restore must record Garage's scale before stopping it"
if grep -Fq 'patch lease' "$GARAGE_STORE"; then
  fail "the stop record must not patch the lock lease, whose resourceVersion guards release"
fi
grep -Fq 'Garage is scaled to 0; start it before copying it' "$GARAGE_STORE" ||
  fail "a Garage already at 0 with no recorded stop must fail with recovery guidance"
grep -Fq 'restoring scale' "$GARAGE_STORE" ||
  fail "an interrupted stop must restore the recorded scale on the next run"
grep -Fq 'garage_stop_record_clear' "$GARAGE_STORE" ||
  fail "a successful start must clear the stop record"
grep -Fq 'could not read Garage' "$GARAGE_STORE" ||
  fail "an unreadable Garage scale must fail, not default to 1"
grep -Fq 'could not ask whether the Garage helper pod' "$GARAGE_STORE" ||
  fail "a failed helper lookup must not be read as the pod being gone"
grep -Fq 'garage_manifest_line' "$BACKUP" ||
  fail "the MANIFEST must claim Garage's volumes only when the archive exists"
grep -Fq 'garage-volume-helper' "$GARAGE_STORE" ||
  fail "helper pods must carry a label that recovery can find"
grep -Fq 'garage_volume_helper_cleanup' "$GARAGE_STORE" ||
  fail "a stale Garage helper must be removed before a new copy starts"
echo "      - checking Garage is quiesced before snapshots"
stop_line="$(grep -n '^garage_stop$' "$BACKUP" | head -1 | cut -d: -f1)"
pg_line="$(grep -n 'pg_dumpall -U postgres' "$BACKUP" | head -1 | cut -d: -f1)"
[ -n "$stop_line" ] && [ -n "$pg_line" ] && [ "$stop_line" -lt "$pg_line" ] ||
  fail "Garage must be stopped before the database and drive snapshots are taken"

echo "      - checking Garage's dynamic secrets travel with its metadata"
grep -Fq 'garage-secrets.json' "$BACKUP" ||
  fail "the backup must export Garage's Secret objects"
grep -Fq 'startswith("garage-")' "$BACKUP" ||
  fail "the export must select Garage's credentials and per-user keys"
grep -Fq 'garage-secrets.json is missing but Garage is deployed' "$RESTORE" ||
  fail "a deployed Garage with no secrets export is an incomplete backup"
grep -Fq 'apply -f "$SOURCE/garage-secrets.json"' "$RESTORE" ||
  fail "the restore must reapply Garage's restored secrets"
grep -Fq 'is not a valid list of Garage Secrets' "$RESTORE" ||
  fail "the restore must reject any archive item that is not a garage- Secret"
grep -Fq '(.metadata.namespace == $ns)' "$RESTORE" ||
  fail "an archived Secret must belong to the restore's namespace"
grep -Fq 'for workload in deployment/garage-webui; do' "$RESTORE" ||
  fail "Garage's console must restart on the restored secrets"

echo "      - checking the portal audit trail travels with the backup"
grep -Fq 'sites-audit.tar' "$BACKUP" ||
  fail "the backup must archive the portal audit trail"
if grep -Fq -- '-T /dev/null' "$BACKUP"; then
  fail "the audit fallback must not tar /dev/null: BusyBox tar fails on an empty archive"
fi
grep -Fq 'sites-audit: the portal audit trail (/data/audit) from sites-data-pvc' "$BACKUP" ||
  fail "the MANIFEST must name the audit trail it took"
grep -Fq 'sites-audit.tar' "$RESTORE" ||
  fail "the restore must read sites-audit.tar"
grep -Fq "grep -Fq 'sites-audit' \"\$SOURCE/MANIFEST\"" "$RESTORE" ||
  fail "the restore must key the archive check off the manifest marker"
grep -Fq 'sites-audit.tar is missing or empty but the manifest says it was taken' "$RESTORE" ||
  fail "a manifest that names the audit archive must require it"
grep -Fq 'sites-audit.tar is empty: the backup is damaged, not old' "$RESTORE" ||
  fail "an empty audit archive must refuse the restore"
grep -Fq 'tar tzf /tmp/sites-audit.tar > /tmp/sites-audit.list' "$RESTORE" ||
  fail "the restore must list the audit archive before extracting"
grep -Fq 'the audit archive has an entry outside audit/' "$RESTORE" ||
  fail "the restore must reject entries outside audit/"
grep -Fq 'the audit archive has a parent traversal' "$RESTORE" ||
  fail "the restore must reject parent traversal entries"
grep -Fq 'the audit archive has a non-regular entry' "$RESTORE" ||
  fail "the restore must reject symlinks and other non-regular entries"
grep -Fq 'the audit archive top-level audit entry is not a directory' "$RESTORE" ||
  fail "the restore must reject a non-directory top-level audit entry"
grep -Fq 'chmod 600 "$snap/audit/audit.jsonl"' "$BACKUP" ||
  fail "the audit snapshot file must be 0600 regardless of the pod umask"
grep -Fq 'chmod 700 /data/audit' "$RESTORE" ||
  fail "the restored audit directory must be 0700"
grep -Fq 'sites-data-pvc' "$RESTORE" ||
  fail "the audit restore must mount the sites volume"
audit_stop_line="$(grep -n '^sites_stop_writer$' "$BACKUP" | head -1 | cut -d: -f1)"
audit_snapshot_line="$(grep -n 'exec -i "${SITES_HELPER_POD}"' "$BACKUP" | head -1 | cut -d: -f1)"
audit_start_line="$(grep -n '^sites_start_writer ||$' "$BACKUP" | head -1 | cut -d: -f1)"
[ -n "$audit_stop_line" ] && [ -n "$audit_snapshot_line" ] && [ -n "$audit_start_line" ] &&
  [ "$audit_stop_line" -lt "$audit_snapshot_line" ] &&
  [ "$audit_snapshot_line" -lt "$audit_start_line" ] ||
  fail "the backup must stop the sites writer before the audit snapshot and start it after"
grep -Fq 'talos-cloud.local/sites-stopped-scale' "$BACKUP" ||
  fail "a sites stop must record the pre-stop scale on its Deployment"
audit_record_line="$(grep -n 'sites_stop_record_set "${replicas}"' "$BACKUP" | head -1 | cut -d: -f1)"
audit_scale_line="$(grep -n 'scale deployment/sites' "$BACKUP" | head -1 | cut -d: -f1)"
[ -n "$audit_record_line" ] && [ -n "$audit_scale_line" ] &&
  [ "$audit_record_line" -lt "$audit_scale_line" ] ||
  fail "the sites stop must record its scale before it is scaled down"

echo "      - checking a real backup round trips"
# Slow and worth it: this is the only assertion in the suite that proves the two
# volumes can be taken and read back.
scratch="$(mktemp -d)"
KUBECTL=(kubectl --kubeconfig ".kube/config")
NS="${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
# Argo CD's self-heal would undo the stopped writers; the window a run adds
# must be gone once the run let the lock go.
assert_no_sync_window() { # <what>
  local windows err
  if windows="$("${KUBECTL[@]}" -n argocd get appproject default -o jsonpath='{.spec.syncWindows}' 2>&1)"; then
    if grep -Fq 'platform-lock:' <<<"${windows}"; then
      fail "$1 left Argo CD's auto-sync paused: ${windows}"
    fi
    return 0
  fi
  # Only a cluster without Argo CD is a reason to skip the check: any other
  # read failure could hide a window left in place.
  case "${windows}" in
  *NotFound* | *"not found"* | *"doesn't have a resource type"* | *"no matches for kind"*)
    return 0
    ;;
  *)
    fail "could not read the AppProject to check for a leftover sync window: ${windows}"
    ;;
  esac
}
audit_aside=no
audit_cleanup_pod="sites-audit-test-$$"
restore_audit_trail() {
  if [ "$audit_aside" != yes ]; then
    return 0
  fi
  if "${KUBECTL[@]}" -n "$NS" exec deployment/sites -- sh -ec \
    '[ -d /data/audit.backup-test-aside ] || { echo "the audit aside is missing" >&2; exit 1; }
     rm -rf /data/audit
     mv /data/audit.backup-test-aside /data/audit' \
    >/dev/null 2>&1; then
    audit_aside=no
    return 0
  fi
  # A failed restore leaves the writers scaled to zero, so sites cannot be
  # exec'd into; mount the same claim through a helper pod instead.
  busybox="$(grep -oE 'busybox:1\.37@sha256:[0-9a-f]{64}' src/apps/sites/k8s/sites.yaml | head -1 || true)"
  if [ -n "$busybox" ] &&
    "${KUBECTL[@]}" -n "$NS" run "$audit_cleanup_pod" --restart=Never \
      --image="$busybox" \
      --overrides="{\"spec\":{\"containers\":[{\"name\":\"audit-restore\",\"image\":\"$busybox\",\"command\":[\"sh\",\"-c\",\"sleep 3600\"],\"volumeMounts\":[{\"name\":\"data\",\"mountPath\":\"/data\"}],\"securityContext\":{\"runAsUser\":0}}],\"volumes\":[{\"name\":\"data\",\"persistentVolumeClaim\":{\"claimName\":\"sites-data-pvc\"}}]}}" \
      >/dev/null 2>&1 &&
    "${KUBECTL[@]}" -n "$NS" wait --for=condition=Ready "pod/${audit_cleanup_pod}" --timeout=120s >/dev/null 2>&1 &&
    "${KUBECTL[@]}" -n "$NS" exec "$audit_cleanup_pod" -- sh -ec \
      '[ -d /data/audit.backup-test-aside ] || { echo "the audit aside is missing" >&2; exit 1; }
       rm -rf /data/audit
       mv /data/audit.backup-test-aside /data/audit' \
      >/dev/null 2>&1; then
    audit_aside=no
  fi
  "${KUBECTL[@]}" -n "$NS" delete pod "$audit_cleanup_pod" --ignore-not-found >/dev/null 2>&1 || true
  if [ "$audit_aside" != no ]; then
    printf 'WARN: could not restore /data/audit from /data/audit.backup-test-aside\n' >&2
    return 1
  fi
  return 0
}
cleanup() {
  local status="$?" failed=no
  restore_audit_trail || failed=yes
  rm -rf "$scratch"
  if [ "$failed" = yes ]; then
    printf 'BACKUP/RESTORE TEST CLEANUP FAILED: original audit trail remains in /data/audit.backup-test-aside\n' >&2
    [ "$status" -ne 0 ] || status=1
  fi
  exit "$status"
}
trap cleanup EXIT
pod="$("${KUBECTL[@]}" -n "$NS" get pod -l app.kubernetes.io/name=nextcloud \
  -o jsonpath='{.items[0].metadata.name}')"
[ -n "$pod" ] || fail "the drive is not running: the fence properties need a live drive"
drive_occ() { "${KUBECTL[@]}" -n "$NS" exec "$pod" -c nextcloud -- \
  runuser -u www-data -- php /var/www/html/occ maintenance:mode; }
# A drive with no schedule is a valid state: the property is that whatever is
# there comes back unchanged, not that a schedule exists.
drive_crontab() { "${KUBECTL[@]}" -n "$NS" exec "$pod" -c nextcloud-cron -- \
  cat /var/spool/cron/crontabs/www-data 2>/dev/null || true; }
maintenance_before="$(drive_occ)"
crontab_before="$(drive_crontab | sha256sum)"

echo "      - checking a run that will not wait is refused, and names the holder"
# The lock is held here rather than by a racing backup: the refusal is then
# deterministic, and it is the same property (a second run never proceeds).
holder="test-$$-$(date +%s)"
lease_now="$(date -u +%Y-%m-%dT%H:%M:%S.000000Z)"
if ! cat <<EOF | "${KUBECTL[@]}" create -f - >/dev/null 2>&1
apiVersion: coordination.k8s.io/v1
kind: Lease
metadata:
  name: platform-lock
  namespace: ${NS}
spec:
  holderIdentity: "${holder}"
  leaseDurationSeconds: 300
  acquireTime: "${lease_now}"
  renewTime: "${lease_now}"
EOF
then
  # A tombstone from an earlier run: the test owns it for the duration.
  "${KUBECTL[@]}" -n "$NS" patch lease platform-lock --type merge \
    -p "{\"spec\":{\"holderIdentity\":\"${holder}\",\"leaseDurationSeconds\":300,\"renewTime\":\"${lease_now}\"}}" \
    >/dev/null || fail "could not take the backup lock for the test"
fi
if BACKUP_LOCK_WAIT_SECONDS=0 make backup DEST="$scratch/refused" >"$scratch/refused.log" 2>&1; then
  fail "a backup must not run while another run holds the lock"
fi
grep -Fq "held by ${holder}" "$scratch/refused.log" ||
  fail "a run that cannot take the lock must name who holds it"
[ ! -e "$scratch/refused/MANIFEST" ] ||
  fail "a refused backup must not write an archive"
mkdir -p "$scratch/fake"
printf 'x\n' >"$scratch/fake/postgres.dump"
if BACKUP_LOCK_WAIT_SECONDS=0 make restore BACKUP="$scratch/fake" VERIFY=1 >"$scratch/refused-restore.log" 2>&1; then
  fail "a restore must not run while another run holds the lock"
fi
grep -Fq "held by ${holder}" "$scratch/refused-restore.log" ||
  fail "a refused restore must name who holds the lock"

# A fence recorded on the lease refuses the next run, whatever its wait: the
# lease expiring is not a promise that the fence is gone. The test records the
# fence and releases its own lock in one patch, so no run can take the lease
# in between, and the refusal lands on the take instead of after a 300s wait.
"${KUBECTL[@]}" -n "$NS" patch lease platform-lock --type merge \
  -p "{\"metadata\":{\"annotations\":{\"talos-cloud.local/uncleared-fence\":\"web worker\"}},\"spec\":{\"holderIdentity\":\"released:${holder}\",\"renewTime\":\"1970-01-01T00:00:00.000000Z\"}}" >/dev/null ||
  fail "could not release the test lock with a fence on it"
if out="$(make backup DEST="$scratch/fenced" 2>&1)"; then
  fail "a lease carrying a fence must refuse the run"
fi
grep -Fq 'a previous run left a fence up' <<<"$out" ||
  fail "a refused run must name the fence it found"
"${KUBECTL[@]}" -n "$NS" patch lease platform-lock --type merge \
  -p '{"metadata":{"annotations":{"talos-cloud.local/uncleared-fence":null}}}' >/dev/null ||
  fail "could not clear the test's fence"
# The refused run released its own attempt; the test takes the lock back, live,
# for the two-copies phase below.
lease_now="$(date -u +%Y-%m-%dT%H:%M:%S.000000Z)"
"${KUBECTL[@]}" -n "$NS" patch lease platform-lock --type merge \
  -p "{\"spec\":{\"holderIdentity\":\"${holder}\",\"leaseDurationSeconds\":300,\"renewTime\":\"${lease_now}\"}}" >/dev/null ||
  fail "could not take the backup lock back for the test"

echo "      - seeding an audit entry for the backup round trip"
audit_marker="{\"at\":\"2020-01-01T00:00:00.000Z\",\"actor\":\"backup-test-${holder}\",\"subject\":\"\",\"action\":\"export.request\",\"outcome\":\"requested\"}"
"${KUBECTL[@]}" -n "$NS" exec deployment/sites -- sh -ec \
  'mkdir -p /data/audit && chmod 700 /data/audit && printf "%s\n" "$1" >> /data/audit/audit.jsonl && chmod 600 /data/audit/audit.jsonl' \
  _ "$audit_marker" >/dev/null ||
  fail "could not seed an audit entry before the backup"

echo "      - checking two copies at once: one waits, the fence comes back"
# Both start under the held lock; releasing it makes them compete for the lease,
# so exactly one runs at a time and the other waits for it.
make backup DEST="$scratch/a" >"$scratch/a.log" 2>&1 &
first=$!
make backup DEST="$scratch/b" >"$scratch/b.log" 2>&1 &
second=$!
both_waited=no
for _ in $(seq 1 60); do
  if grep -Fq "held by ${holder}" "$scratch/a.log" &&
    grep -Fq "held by ${holder}" "$scratch/b.log"; then
    both_waited=yes
    break
  fi
  sleep 1
done
[ "$both_waited" = yes ] ||
  fail "both copies must announce the lock holder they are waiting for"
"${KUBECTL[@]}" -n "$NS" patch lease platform-lock --type merge \
  -p "{\"spec\":{\"holderIdentity\":\"released:${holder}\",\"renewTime\":\"1970-01-01T00:00:00.000000Z\"}}" \
  >/dev/null || fail "could not release the test lock"
wait "$first" || fail "the first backup failed after the lock was released"
wait "$second" || fail "the second backup failed after the lock was released"
for run in a b; do
  for artifact in postgres.dump forgejo-data.tar nextcloud-data.tar sites-audit.tar garage-data.tar garage-secrets.json s3-gateway-state.tar s3-gateway-secrets.json MANIFEST; do
    [ -s "$scratch/$run/$artifact" ] || fail "the $run backup is missing a non-empty $artifact"
  done
done
for run in a b; do
  tar xzf "$scratch/$run/sites-audit.tar" -C "$scratch/$run"
  grep -Fq "$audit_marker" "$scratch/$run/audit/audit.jsonl" ||
    fail "the $run audit archive must preserve the seeded JSON line"
  [ "$(stat -c '%a' "$scratch/$run/audit")" = 700 ] ||
    fail "the $run audit archive directory must be 0700"
  [ "$(stat -c '%a' "$scratch/$run/audit/audit.jsonl")" = 600 ] ||
    fail "the $run audit archive file must be 0600"
done
"${KUBECTL[@]}" -n "$NS" rollout status statefulset/garage --timeout=120s >/dev/null ||
  fail "a backup must leave Garage running again"
# Serialisation, not just success: one of the two must have waited for the
# other's lease, which cannot happen if they ran at the same time.
others="$(grep -h 'is held by' "$scratch/a.log" "$scratch/b.log" |
  grep -v -e "held by ${holder};" -e "held by released:${holder};" || true)"
[ -n "$others" ] ||
  fail "the two copies must have serialised: neither waited for the other"
assert_no_sync_window "a backup"
# Both taken, one after the other, and the drive left exactly as it was found.
maintenance_after="$(drive_occ)"
[ "$maintenance_after" = "$maintenance_before" ] ||
  fail "the maintenance fence did not come back as found: '${maintenance_before}' then '${maintenance_after}'"
crontab_after="$(drive_crontab | sha256sum)"
[ "$crontab_after" = "$crontab_before" ] ||
  fail "the cron crontab did not come back as found"

if ! grep -Fq 'nextcloud: the nextcloud-data-pvc volume' "$scratch/a/MANIFEST"; then
  fail "the drive's volume is data a rebuild cannot recreate; the MANIFEST must name it"
fi
if ! grep -Fq 'sites-audit: the portal audit trail (/data/audit) from sites-data-pvc' "$scratch/a/MANIFEST"; then
  fail "the MANIFEST must name the audit trail it archived"
fi
if ! grep -Fq 'garage: the garage-meta-pvc and garage-data-pvc volumes' "$scratch/a/MANIFEST"; then
  fail "Garage holds the drive's files now; the MANIFEST must name its volumes"
fi
if ! grep -Fq 'garage-secrets: garage-* Secrets' "$scratch/a/MANIFEST"; then
  fail "the MANIFEST must name the Garage credentials it exported"
fi
if ! grep -Fq 'postgres: pg_dumpall' "$scratch/a/MANIFEST"; then
  fail "the MANIFEST must say what was taken, or a restore is a guess about its content"
fi

out="$(make restore BACKUP="$scratch/a" VERIFY=1 2>&1)" || fail "the backup does not verify"
case "$out" in
  *Verified:*) ;;
  *) fail "the verification must report what it restored, observed: ${out: -120}" ;;
esac
if grep -q ' 0 tables' <<<"$(grep -E '^    (forgejo|keycloak) ' <<<"$out")"; then
  fail "a database restored no tables — the dump is not carrying data"
fi

echo "      - checking a backup taken before the audit trail exists"
# Move the trail aside (its data stays recoverable), run a backup with no
# /data/audit at all — the branch where BusyBox tar must still produce a valid
# archive — and check both the archive and that a real restore recreates the
# dir. The EXIT trap returns the original trail after the restore's empty dir.
"${KUBECTL[@]}" -n "$NS" exec deployment/sites -- sh -ec \
  'mv /data/audit /data/audit.backup-test-aside' >/dev/null ||
  fail "could not move the audit trail aside"
audit_aside=yes
if ! make backup DEST="$scratch/noaudit" >"$scratch/noaudit.log" 2>&1; then
  fail "a backup with no audit trail yet must succeed: $(tail -5 "$scratch/noaudit.log")"
fi
[ -s "$scratch/noaudit/sites-audit.tar" ] ||
  fail "the no-trail backup must still carry sites-audit.tar"
entries="$(tar tzf "$scratch/noaudit/sites-audit.tar")"
[ "$entries" = "audit/" ] ||
  fail "the no-trail archive must hold only the empty audit/ directory, got: ${entries}"
out="$(make restore BACKUP="$scratch/noaudit" 2>&1)" ||
  fail "the no-trail backup does not restore"
assert_no_sync_window "the restore"
"${KUBECTL[@]}" -n "$NS" rollout status deployment/sites --timeout=300s >/dev/null ||
  fail "the sites deployment did not come back after the restore"
"${KUBECTL[@]}" -n "$NS" exec deployment/sites -- sh -ec \
  'test -d /data/audit && [ "$(stat -c %a /data/audit)" = 700 ] && [ -z "$(ls -A /data/audit)" ]' >/dev/null ||
  fail "the restore must recreate the empty /data/audit directory as 0700"

echo "    - the backup round trips"
