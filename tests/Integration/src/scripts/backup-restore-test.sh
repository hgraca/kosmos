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

echo "      - checking a real backup round trips"
# Slow and worth it: this is the only assertion in the suite that proves the two
# volumes can be taken and read back.
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
make backup DEST="$scratch/backup" >/dev/null 2>&1 || fail "make backup failed"
for artifact in postgres.dump forgejo-data.tar MANIFEST; do
  [ -s "$scratch/backup/$artifact" ] || fail "the backup is missing a non-empty $artifact"
done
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
