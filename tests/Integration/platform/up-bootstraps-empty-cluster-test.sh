#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "UP BOOTSTRAP TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that 'make up' bootstraps a cluster created from nothing"

MAKEFILE_PATH="Makefile"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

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

body_line_of() {
  local body="$1" pattern="$2"
  grep -n -- "$pattern" <<<"$body" | head -1 | cut -d: -f1 || true
}

up_body="$(target_body up)"
if [ -z "$up_body" ]; then
  fail "Could not read up target body from Makefile"
fi

# ─── Test 1: up detects a cluster with no workloads ─────────────────────────

echo "      - checking up counts deployments in the kosmos namespace before declaring readiness"

grep -Fq 'get deployments --no-headers' <<<"$up_body" || fail "up does not count deployments in the namespace"
grep -Fq 'wc -l' <<<"$up_body" || fail "up does not measure the deployment count"
grep -Fq -- '-eq 0' <<<"$up_body" || fail "up does not branch on an empty namespace"

# ─── Test 2: up bootstraps in the right place ───────────────────────────────

echo "      - checking up calls the bootstrap target after the app images are built"

bootstrap_call_line="$(body_line_of "$up_body" '$(MAKE) bootstrap')"
[ -n "$bootstrap_call_line" ] || fail "up does not call \$(MAKE) bootstrap"

image_build_line="$(body_line_of "$up_body" 'build-image.sh')"
[ -n "$image_build_line" ] || fail "up no longer builds app images"
[ "$bootstrap_call_line" -gt "$image_build_line" ] || fail "bootstrap (line $bootstrap_call_line) must run AFTER the image build loop (line $image_build_line)"

ready_message_line="$(body_line_of "$up_body" 'Cluster is up and all services are ready')"
[ -n "$ready_message_line" ] || fail "up no longer prints the readiness message"
[ "$bootstrap_call_line" -lt "$ready_message_line" ] || fail "bootstrap (line $bootstrap_call_line) must run BEFORE the readiness message (line $ready_message_line)"

# ─── Test 3: bootstrap applies postgres before the alphabetical loop ────────

echo "      - checking bootstrap provisions postgresql first, then applies everything and seeds"

bootstrap_body="$(target_body bootstrap)"
[ -n "$bootstrap_body" ] || fail "Missing bootstrap target"

postgres_line="$(body_line_of "$bootstrap_body" '$(MAKE) apply APP=postgresql')"
[ -n "$postgres_line" ] || fail "bootstrap does not apply postgresql on its own first"

full_apply_line="$(grep -n '^[[:space:]]*\$(MAKE) apply[[:space:]]*$' <<<"$bootstrap_body" | head -1 | cut -d: -f1 || true)"
[ -n "$full_apply_line" ] || fail "bootstrap does not run a full \$(MAKE) apply"
[ "$postgres_line" -lt "$full_apply_line" ] || fail "postgresql (line $postgres_line) must be applied BEFORE the full apply (line $full_apply_line)"

seed_line="$(body_line_of "$bootstrap_body" '$(MAKE) seed')"
[ -n "$seed_line" ] || fail "bootstrap does not seed the platform"
[ "$full_apply_line" -lt "$seed_line" ] || fail "the full apply (line $full_apply_line) must run BEFORE the seed (line $seed_line)"

health_line="$(body_line_of "$bootstrap_body" '$(MAKE) wait-ready')"
[ -n "$health_line" ] || fail "bootstrap does not re-run wait-ready once the apps exist"
[ "$seed_line" -lt "$health_line" ] || fail "the seed (line $seed_line) must run BEFORE wait-ready (line $health_line)"

# ─── Test 4: reset does not repeat what up now does ─────────────────────────

echo "      - checking reset no longer repeats the apply and seed steps that up performs"

reset_rule="$(grep -E '^reset:' "$MAKEFILE_PATH" | head -1 || true)"
[ -n "$reset_rule" ] || fail "Missing reset target"

if grep -q 'apply' <<<"$reset_rule"; then
  fail "reset still runs apply, which up now performs"
fi

if grep -q 'seed' <<<"$reset_rule"; then
  fail "reset still runs seed, which up now performs"
fi

grep -Eq '(^|[[:space:]])up([[:space:]]|$)' <<<"$reset_rule" || fail "reset no longer runs up"

echo "    - up bootstraps an empty cluster end to end"
