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
# would leave the pod holding it and the drive would stay Pending.
grep -Fq 'delete pod nextcloud-backup --ignore-not-found' "$BACKUP" ||
  fail "the backup trap must delete its copy pod, or the claim stays held"
grep -Fq 'delete pod nextcloud-restore --ignore-not-found' "$RESTORE" ||
  fail "the restore must clean its pod up on the failure path too"
grep -Eq 'deployment/nextcloud deployment/keycloak; do' "$RESTORE" ||
  fail "a restore stops the drive with the other writers, so it must start it again"
grep -Fq 'deployment/nextcloud deployment/keycloak; do' "$RESTORE" ||
  fail "and wait for it, like the others"
# The drive writes its own database, so it is stopped before the dump, not after.
quiesce_line="$(grep -n 'Quiescing the drive' "$BACKUP" | cut -d: -f1)"
dump_line="$(grep -n 'pg_dumpall -U postgres' "$BACKUP" | cut -d: -f1)"
[ -n "$quiesce_line" ] && [ -n "$dump_line" ] && [ "$quiesce_line" -lt "$dump_line" ] ||
  fail "the drive must be quiesced before the database is dumped"
grep -Fq 'for workload in deployment/keycloak deployment/forgejo deployment/nextcloud' "$RESTORE" ||
  fail "a failed restore must put the writers back, not leave them stopped"
grep -Fq 'deployment/sites deployment/forgejo deployment/nextcloud deployment/keycloak; do' "$RESTORE" ||
  fail "the restart phase must start the drive"
grep -Fq 'statefulset/postgresql deployment/forgejo deployment/nextcloud deployment/keycloak; do' "$RESTORE" ||
  fail "the rollout phase must wait for the drive"
# A writer that is still terminating writes into the copy.
grep -Fq 'refusing to copy a live volume' "$BACKUP" ||
  fail "the backup must fail when the drive does not stop"
grep -Fq 'refusing to restore under a writer' "$RESTORE" ||
  fail "the restore must fail when the drive does not stop"

# A cleanup that fails must stop the extraction, or the archive lands on stale
# files and the step still reports success.
if grep -Fq -- "-exec rm -rf -- {} + 2>/dev/null" "$RESTORE"; then
  fail "the extraction's cleanup must not swallow its own failure"
fi
grep -Fq "sh -ec 'find /www" "$RESTORE" || fail "the drive extraction must abort on a failed cleanup"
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
grep -Fq 'for writer in forgejo keycloak nextcloud sites sites-sync sites-sessions' "$RESTORE" ||
  fail "every stopped writer must be waited for, not just the two with volumes"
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
