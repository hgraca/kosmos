#!/usr/bin/env bash
# The cluster is disposable and its data is not. A backup nobody has restored is a
# hope, so this exercises the round trip rather than asserting that a script exists.

set -euo pipefail

fail() {
  echo "BACKUP/RESTORE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the backup and restore path"

BACKUP="src/scripts/backup.sh"
RESTORE="src/scripts/restore.sh"

for f in "$BACKUP" "$RESTORE" Makefile; do
  [ -f "$f" ] || fail "missing $f"
done
for f in "$BACKUP" "$RESTORE"; do
  [ -x "$f" ] || fail "$f must be executable"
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

echo "      - checking the drive copy cannot outlive a failure"
# The helper holds a ReadWriteOnce claim: a trap that only scaled the app back up
# The drive is quiesced, never stopped: a stopped pod costs an outage and, on a
# cluster running a locally-built image, risks that image being evicted before
# the pod comes back.
grep -Fq 'maintenance:mode --on' "$BACKUP" || fail "the backup must quiesce the drive"
if grep -qE 'scale deployment/nextcloud --replicas=0' "$BACKUP"; then
  fail "a backup may not stop the drive"
fi
# The one place a restore stops it is the lost-cluster path, where the drive has
# no pod to extract through at all — and only after that has been established.
# The lost-cluster stop comes after the state it depends on has been read.
fallback_line="$(grep -n 'ready_replicas:-0' "$RESTORE" | head -1 | cut -d: -f1)"
if [ -n "$fallback_line" ]; then
  tail -n +"$fallback_line" "$RESTORE" | grep -Fq 'scale deployment/nextcloud --replicas=0' ||
    fail "the lost-cluster path must be able to stop the drive"
fi
# The failure path stops the drive too: a pod recreated on half-restored files
# writes, and its next start is what brings the crontab back.
grep -Fq 'The restore failed after data was written' "$RESTORE" ||
  fail "a post-write failure must say what it left behind"
for script in "$BACKUP" "$RESTORE"; do
  grep -Fq 'exec -i deployment/nextcloud' "$script" ||
    fail "$(basename "$script") must copy the drive through the running pod"
done
# The drive writes its own database, so it is quiesced before the dump.
quiesce_line="$(grep -n 'Quiescing the drive' "$BACKUP" | cut -d: -f1)"
dump_line="$(grep -n 'pg_dumpall -U postgres' "$BACKUP" | cut -d: -f1)"
[ -n "$quiesce_line" ] && [ -n "$dump_line" ] && [ "$quiesce_line" -lt "$dump_line" ] ||
  fail "the drive must be quiesced before the database is dumped"
# A DROP DATABASE needs the drive's connections gone, and it keeps its pod.
grep -Fq 'pg_terminate_backend' "$RESTORE" ||
  fail "the restore must end the drive's connections, not stop the drive"
# Ending them is not enough: the drive's cron sidecar retries every five minutes.
grep -Fq 'ALLOW_CONNECTIONS false' "$RESTORE" ||
  fail "the database must refuse new connections while it is replaced"
# The web fence does not cover the worker: its crontab is taken and put back.
for script in "$BACKUP" "$RESTORE"; do
  grep -Fq 'pause_nextcloud_cron' "$script" ||
    fail "$(basename "$script") must fence the drive's cron worker"
  grep -Fq 'resume_nextcloud_cron' "$script" ||
    fail "$(basename "$script") must put the crontab back"
done
[ -f src/scripts/nextcloud-fence.sh ] ||
  fail "the fence mechanics live in one shared file"
grep -Fq 'NEXTCLOUD_CRON_FILE' src/scripts/nextcloud-fence.sh ||
  fail "the fence must name the crontab it removes"
grep -Fq 'could not close the drive' "$RESTORE" ||
  fail "the database fence must fail the restore when it cannot be set"
# A job already running is not stopped by taking the crontab away.
grep -Fq 'pkill -f cron.php' src/scripts/nextcloud-fence.sh ||
  fail "the fence must stop a job that is already running"
grep -Fq "could not read the drive's crontab" src/scripts/nextcloud-fence.sh ||
  fail "an unreadable crontab must fail, not read as no worker"
grep -Fq "could not put the drive's crontab back" src/scripts/nextcloud-fence.sh ||
  fail "a crontab that cannot be restored must be reported"
grep -Fq 'predates the drive' "$RESTORE" ||
  fail "a backup older than the drive has no database to fence"
# Only a fence this run put up is this run's to clear.
grep -Fq 'was_quiesced' "$RESTORE" || fail "the restore must know whose fence it is clearing"
# No pod, no crontab to take.
grep -Fq 'get pod' "$RESTORE" || fail "the cross checks the pod it fences"
grep -Fq '_nextcloud_cron_fenced=yes' src/scripts/nextcloud-fence.sh ||
  fail "the fence is recorded before the wait, or a timeout strands the crontab"
grep -Fq 'for workload in deployment/keycloak deployment/forgejo deployment/sites' "$RESTORE" ||
  fail "a failed restore must put the writers back, not leave them stopped"
grep -Fq 'deployment/sites deployment/forgejo deployment/keycloak; do' "$RESTORE" ||
  fail "the restart phase must start the writers it stopped"
grep -Fq 'delete pod -l app.kubernetes.io/name=nextcloud' "$RESTORE" ||
  fail "the drive comes back last, through a fresh pod"
# The archived config can carry a fence the operator never set.
grep -Fq 'a fence the operator meant to keep' "$RESTORE" ||
  fail "the restore must clear a fence the archive carried"
grep -Fq 'statefulset/postgresql deployment/forgejo deployment/keycloak; do' "$RESTORE" ||
  fail "the rollout phase must wait for them"
grep -Fq 'nextcloud_maintenance off' "$RESTORE" ||
  fail "the drive must leave maintenance mode when the restore succeeds"
grep -Fq 'refusing to restore under a writer' "$RESTORE" ||
  fail "the restore must fail when a writer does not stop"

# A cleanup that fails must stop the extraction, or the archive lands on stale
# files and the step still reports success.
if grep -Fq -- "-exec rm -rf -- {} + 2>/dev/null" "$RESTORE"; then
  fail "the extraction's cleanup must not swallow its own failure"
fi
grep -Fq "sh -ec 'cd /var/www/html && find data custom_apps themes" "$RESTORE" ||
  fail "the extraction clears the subtrees that are wholly the drive's, and nothing else"
# `config` carries the chart's own file mounts, and removing inside it answers
# EBUSY — after `data` and `custom_apps` have already been emptied.
# `config` is read from the copied archive in its own pass, never emptied.
while read -r cleared; do
  [ "$cleared" = "data custom_apps themes" ] ||
    fail "an extraction clears '${cleared}'; config is the chart's, and clearing it answers EBUSY"
done < <(grep -oE 'find [a-z_ ]+ -mindepth' "$RESTORE" | sed 's/^find //; s/ -mindepth$//')
grep -Fq -- "--exclude=\"config/*\"" "$RESTORE" ||
  fail "the extraction must exclude config from the wholesale pass"
grep -Fq 'tar xzf /tmp/nextcloud-data.tar -C /var/www/html config/config.php' "$RESTORE" ||
  fail "the instance's own config.php must come back, and only it"
for script in "$BACKUP" "$RESTORE"; do
  grep -Fq -- '-c nextcloud' "$script" ||
    fail "$(basename "$script") must name the container: the pod runs two"
done
grep -Fq 'currently $([ "$want" = on ]' "$RESTORE" ||
  fail "maintenance mode must be read back, not assumed"
grep -Fq 'delete pod -l app.kubernetes.io/name=nextcloud' "$RESTORE" ||
  fail "the drive must restart on the restored files, or its opcache is the old one"
grep -Fq 'the drive did not leave maintenance mode' "$BACKUP" ||
  fail "a backup that leaves the drive on 503 is a failed backup"
grep -Fq 'was_in_maintenance' "$BACKUP" ||
  fail "the backup must leave maintenance mode as it found it"
# A restored config.php carries the state the backup was taken under.
grep -Fq 'a fence the operator meant to keep' "$RESTORE" ||
  fail "a restore must clear the fence the archive may carry"
grep -Fq 'was_quiesced=unknown' "$RESTORE" ||
  fail "an unreadable fence state is neither on nor off"
# `pg_dumpall --clean` emits `DROP ROLE postgres`, and a session cannot drop the
# role it is connected as: ON_ERROR_STOP would abort the restore on it.
grep -Fq "CREATE ROLE postgres;" "$RESTORE" ||
  fail "the restore must drop that line, or it stops on the superuser"
# Once data has been written, a failure must leave the platform stopped.
# Set immediately before an extraction, not when the section starts: a helper
# that never starts has written nothing.
[ "$(grep -c 'restore_written=1' "$RESTORE")" -ge 2 ] ||
  fail "each extraction must mark that data is about to be written"
grep -B1 -A1 'restore_written=1' "$RESTORE" | grep -Fq 'exec -i' ||
  fail "the marker must sit beside the extraction it guards"
grep -Fq 'trap - EXIT' "$RESTORE" || fail "a successful restore must disarm the failure trap"
# A CronJob has no replicas: `scale` answers "not scalable" and the seeder keeps
# writing to the database the dump is about to replace.
if grep -qE 'scale cronjob/seeder' "$RESTORE"; then
  fail "the seeder must be suspended, not scaled"
fi
grep -Fq "patch cronjob/seeder" "$RESTORE" || fail "the restore must suspend the seeder"
# It writes; it comes back after the writers have proven they start.
resume_line="$(grep -n '^resume_seeder$' "$RESTORE" | tail -1 | cut -d: -f1)"
rollout_line="$(grep -n 'rollout status' "$RESTORE" | tail -1 | cut -d: -f1)"
[ -n "$resume_line" ] && [ -n "$rollout_line" ] && [ "$resume_line" -gt "$rollout_line" ] ||
  fail "the seeder must resume only after the rollout checks"
# A deployed drive with no archive is a damaged backup, not an old one.
grep -Fq 'the backup is incomplete' "$RESTORE" ||
  fail "a missing archive beside a deployed drive must fail"
grep -Fq 'for writer in forgejo keycloak sites sites-sync sites-sessions' "$RESTORE" ||
  fail "every stopped writer must be waited for, not just the one with a volume"
grep -Fq 'the writers stay stopped' "$RESTORE" ||
  fail "a failure after data was written must not start the platform again"

# One pinned reference, used by the pod as well as by --image.
if grep -Fq '"image":"busybox"' "$BACKUP" "$RESTORE"; then
  fail "the helper containers must carry the pinned reference, not a mutable tag"
fi

echo "      - checking a real backup round trips"
# Slow and worth it: this is the only assertion in the suite that proves the two
# volumes can be taken and read back.
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
make backup DEST="$scratch/backup" >/dev/null 2>&1 || fail "make backup failed"
for artifact in postgres.dump forgejo-data.tar nextcloud-data.tar MANIFEST; do
  [ -s "$scratch/backup/$artifact" ] || fail "the backup is missing a non-empty $artifact"
done
if ! grep -Fq 'nextcloud: the nextcloud-data-pvc volume' "$scratch/backup/MANIFEST"; then
  fail "the drive's volume is data a rebuild cannot recreate; the MANIFEST must name it"
fi
if ! grep -Fq 'postgres: pg_dumpall' "$scratch/backup/MANIFEST"; then
  fail "the MANIFEST must say what was taken, or a restore is a guess about its content"
fi

out="$(make restore BACKUP="$scratch/backup" VERIFY=1 2>&1)" || fail "the backup does not verify"
case "$out" in
  *Verified:*) ;;
  *) fail "the verification must report what it restored, observed: ${out: -120}" ;;
esac
if grep -q ' 0 tables' <<<"$(grep -E '^    (forgejo|keycloak) ' <<<"$out")"; then
  fail "a database restored no tables — the dump is not carrying data"
fi

echo "    - the backup round trips"
