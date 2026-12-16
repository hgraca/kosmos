#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "APPLY ORDER TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that 'make apply' provisions what its consumers read"

MAKEFILE_PATH="Makefile"
[ -f "$MAKEFILE_PATH" ] || fail "Missing Makefile"

# Body of a target: every recipe line, stopping at the next target.
target_body() {
  local target="$1"
  awk -v target="$target" '
    BEGIN { in_target = 0 }
    $0 ~ "^" target ":" { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
}

apply_body="$(target_body apply)"
loop_line="$(grep -E 'for app_k8s_dir in ' <<<"$apply_body" | head -1 || true)"
[ -n "$loop_line" ] || fail "apply has no app loop"
loop_block="$(awk '/for app_k8s_dir in /{f=1} f{print} f && /^[[:space:]]*done[[:space:]]*$/ {exit}' <<<"$apply_body")"

position() {
  awk -v s="$1" '{ i = index($0, s); print (i == 0 ? "" : i - 1) }' <<<"$loop_line"
}

echo "      - checking the providers come before the glob"
# euro-office (e) and nextcloud (n) both read a database and a Secret this loop
# creates, and sort ahead of postgresql (p) and valkey (v): the glob alone
# would start them against a database and a Secret that do not exist yet.
postgres="$(position 'src/apps/postgresql/k8s')"
[ -n "$postgres" ] || fail "the loop must name postgresql ahead of the glob"
valkey="$(position 'src/apps/valkey/k8s')"
[ -n "$valkey" ] || fail "the loop must name valkey ahead of the glob"
# talk and whiteboard (t, w) sort after nextcloud (n), but the drive's seed reads
# the Secrets they write, so they must be applied before the drive.
talk="$(position 'src/apps/talk/k8s')"
[ -n "$talk" ] || fail "the loop must name talk ahead of the glob"
whiteboard="$(position 'src/apps/whiteboard/k8s')"
[ -n "$whiteboard" ] || fail "the loop must name whiteboard ahead of the glob"
glob="$(position 'src/apps/*/k8s')"
[ -n "$glob" ] || fail "the loop must still glob every app"

[ "$postgres" -lt "$glob" ] ||
  fail "postgresql must be applied before a consumer reads its database"
[ "$valkey" -lt "$glob" ] ||
  fail "valkey must be applied before a consumer reads its Secret"
[ "$talk" -lt "$glob" ] ||
  fail "talk must be applied before the drive's seed reads its Secret"
[ "$whiteboard" -lt "$glob" ] ||
  fail "whiteboard must be applied before the drive's seed reads its Secret"

echo "      - checking the named apps are not applied twice"
grep -Fq 'case "$$seen "' <<<"$loop_block" ||
  fail "an app named ahead of the glob must be skipped when the glob reaches it"

echo "      - checking a failed app stops the loop"
grep -Fq '|| exit 1' <<<"$loop_block" ||
  fail "a failed app must fail the apply, not be followed by the next one"

echo "    - apply order is valid"
