#!/usr/bin/env bash
# Security and accountability: Keycloak events, portal audit trail, backup
# permissions, accepted-risk record and breach detection hooks.

set -euo pipefail

fail() {
  echo "SECURITY AUDIT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating security, audit and backup protection"

REALM="src/apps/keycloak/config/kosmos-realm.json"
BOOTSTRAP="src/apps/keycloak/scripts/bootstrap.sh"
SERVER="src/apps/sites/server.js"
AUDIT="src/apps/sites/audit.js"
BACKUP="src/scripts/backup.sh"
SECURITY="docs/legal/security.md"
BREACH="docs/legal/breach-response.md"
RETENTION="docs/legal/retention-schedule.md"
ROPA="docs/legal/ropa.md"
README_LEGAL="docs/legal/README.md"

for f in "$REALM" "$BOOTSTRAP" "$SERVER" "$AUDIT" "$BACKUP" "$SECURITY" \
  "$BREACH" "$RETENTION" "$ROPA" "$README_LEGAL" \
  src/apps/sites/test/audit.test.js; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking Keycloak events are enabled in the template and apply path"
grep -Fq '"eventsEnabled": true' "$REALM" || fail "realm template must enable events"
grep -Fq '"adminEventsEnabled": true' "$REALM" ||
  fail "realm template must enable admin events"
grep -Fq 'eventsEnabled=true' "$BOOTSTRAP" ||
  fail "bootstrap must apply eventsEnabled to an existing realm"
grep -Fq 'adminEventsEnabled=true' "$BOOTSTRAP" ||
  fail "bootstrap must apply adminEventsEnabled to an existing realm"
grep -Fq '"eventsExpiration": 7776000' "$REALM" ||
  fail "eventsExpiration must cap the Keycloak events at 90 days"

echo "      - checking the portal audit trail"
grep -Fq "require('./audit')" "$SERVER" || fail "server must load the audit module"
grep -Fq "action: 'deletion.request'" "$SERVER" ||
  fail "deletion requests must be audited"
grep -Fq "action: 'export.request'" "$SERVER" ||
  fail "export requests must be audited"
grep -Fq "action: 'rectification.email'" "$SERVER" ||
  fail "email changes must be audited"
grep -Fq "action: 'rectification.password'" "$SERVER" ||
  fail "password changes must be audited"
grep -Fq 'function audited(res, entry' "$SERVER" ||
  fail "sensitive actions must go through a fail-closed audit helper"
# Four routes from the audit story plus the name rectification added here.
[ "$(grep -c '!audited(' "$SERVER")" -eq 5 ] ||
  fail "every sensitive action must check the audit write result"
[ "$(grep -c 'auditRecord(AUDIT_DIR' "$SERVER")" -eq 1 ] ||
  fail "audit writes must only happen inside the audited helper"
del_audit=$(grep -n "action: 'deletion.request'" "$SERVER" | head -1 | cut -d: -f1)
del_queue=$(grep -n 'requestDeletion(DELETION_DIR' "$SERVER" | head -1 | cut -d: -f1)
[ "$del_audit" -lt "$del_queue" ] ||
  fail "deletion must be recorded before it is scheduled"
exp_audit=$(grep -n "action: 'export.request'" "$SERVER" | head -1 | cut -d: -f1)
exp_queue=$(grep -n 'queueExport(EXPORT_DIR' "$SERVER" | head -1 | cut -d: -f1)
[ "$exp_audit" -lt "$exp_queue" ] ||
  fail "export must be recorded before it is queued"
email_route=$(grep -n "url.pathname === '/account/email'" "$SERVER" | head -1 | cut -d: -f1)
email_audit=$(awk -v r="$email_route" 'NR>r && /action: .rectification.email./{print NR; exit}' "$SERVER")
email_fetch=$(awk -v r="$email_route" 'NR>r && /encodeURIComponent\(session.sub\)}\/email/{print NR; exit}' "$SERVER")
[ -n "$email_audit" ] && [ -n "$email_fetch" ] && [ "$email_audit" -lt "$email_fetch" ] ||
  fail "email rectification must be recorded before the provider call"
pw_audit=$(grep -n "action: 'rectification.password'" "$SERVER" | head -1 | cut -d: -f1)
pw_fetch=$(grep -n 'encodeURIComponent(session.sub)}/password' "$SERVER" | head -1 | cut -d: -f1)
[ "$pw_audit" -lt "$pw_fetch" ] ||
  fail "password rectification must be recorded before the provider call"
grep -Fq 'audit.js' src/apps/sites/Dockerfile || fail "the image must copy audit.js"
grep -Fq 'recursive: true, mode: 0o700' "$AUDIT" || fail "audit dir must be 0700"
grep -Fq 'mode: 0o600' "$AUDIT" || fail "audit file must be 0600"
if grep -Fq 'password:' "$AUDIT" || grep -Fq 'token:' "$AUDIT"; then
  fail "the audit record must not store passwords or tokens"
fi

echo "      - checking backup permissions"
grep -Fq 'umask 077' "$BACKUP" || fail "backup must run under umask 077"
grep -Fq 'chmod 700 "$DEST"' "$BACKUP" || fail "backup dir must be 0700"
grep -Fq 'chmod 600 "$DEST"/*' "$BACKUP" || fail "backup files must be 0600"
grep -Fq 'sites-audit.tar' "$BACKUP" ||
  fail "the backup must archive the portal audit trail"
grep -Fq 'lastIndexOf(10)' "$BACKUP" ||
  fail "the audit snapshot must keep complete lines only"
if grep -Fq 'readFileSync' "$BACKUP"; then
  fail "the audit snapshot must stream instead of loading the whole log"
fi
grep -Fq 'fs.readSync(fd,buf,0,buf.length,null)' "$BACKUP" ||
  fail "the audit snapshot must stream the log in chunks"
grep -Fq 'mktemp -d' "$BACKUP" ||
  fail "the backup must snapshot the audit trail before archiving"
grep -Fq 'sites-audit.tar' src/scripts/restore.sh ||
  fail "the restore must restore the portal audit trail"

echo "      - checking risks and detection hooks are recorded"
grep -Fq 'plain TCP in-cluster' "$SECURITY" ||
  fail "security notes must record the plain-TCP Postgres risk"
grep -Fq 'encrypted at rest' "$SECURITY" ||
  fail "security notes must record the backup encryption requirement"
grep -Fq 'Keycloak events' "$SECURITY" || fail "security notes must mention events"
grep -Fq '## Detection hooks' "$BREACH" ||
  fail "breach response must carry the detection hooks"
grep -Fq 'audit.jsonl' "$BREACH" || fail "breach response must point at the audit log"
grep -Fq 'security.md' "$README_LEGAL" || fail "legal README must index security.md"
grep -Fq 'implemented (S7 Task 1, S6 Task 2)' "$RETENTION" ||
  fail "retention schedule must record Keycloak events enabled"
grep -Fq 'implemented (S7 Task 2)' "$RETENTION" ||
  fail "retention schedule must record the portal audit record implemented"

echo "    security, audit and backup contract is valid"
