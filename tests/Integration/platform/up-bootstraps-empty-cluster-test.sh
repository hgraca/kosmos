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

echo "      - checking up probes the namespace's pods and fails loudly when the probe fails"

grep -Fq 'get pods --no-headers' <<<"$up_body" || fail "up does not probe the namespace's pods (deployments miss statefulsets)"

# The probe is captured, so a failing kubectl is visible instead of reading as empty.
if grep -Fq '| wc -l' <<<"$up_body"; then
  fail "up pipes the probe into wc, which hides a kubectl failure behind an empty count"
fi

grep -Fq -- '-z' <<<"$up_body" || fail "up does not branch on empty output"
grep -Fq 'exit 1' <<<"$up_body" || fail "up does not fail when the cluster state cannot be read"

# ─── Test 1b: the bootstrap call is inside the conditional ──────────────────

echo "      - checking \$(MAKE) bootstrap is guarded by the probe, not unconditional"

probe_block="$({
  awk '
    BEGIN { in_block = 0 }
    in_block == 0 && /kubectl/ && /get pods/ { in_block = 1 }
    in_block == 1 { print }
    in_block == 1 && /^[[:space:]]*fi[[:space:]]*$/ { exit }
  ' <<<"$up_body"
} || true)"

[ -n "$probe_block" ] || fail "Could not isolate the probe block from the up target"

grep -Fq '$(MAKE) bootstrap' <<<"$probe_block" || fail "\$(MAKE) bootstrap is not inside the probe's if block"
grep -Fq 'exit 1' <<<"$probe_block" || fail "the probe block does not fail when kubectl fails"

bootstrap_calls="$(grep -Fc '$(MAKE) bootstrap' <<<"$up_body")"
[ "$bootstrap_calls" -eq 1 ] || fail "up calls bootstrap $bootstrap_calls times; exactly one guarded call is expected"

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

full_apply_line="$(grep -nE '^[[:space:]]*\$\(MAKE\) apply([[:space:]]|$)' <<<"$bootstrap_body" | grep -v 'APP=' | head -1 | cut -d: -f1 || true)"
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

reset_rule="$(awk '
  /^reset:/ { in_rule = 1 }
  in_rule == 1 { print }
  in_rule == 1 && !/\\[[:space:]]*$/ { exit }
' "$MAKEFILE_PATH")"
[ -n "$reset_rule" ] || fail "Missing reset target"

if grep -q 'apply' <<<"$reset_rule"; then
  fail "reset still runs apply, which up now performs"
fi

if grep -q 'seed' <<<"$reset_rule"; then
  fail "reset still runs seed, which up now performs"
fi

grep -Eq '(^|[[:space:]])up([[:space:]]|$)' <<<"$reset_rule" || fail "reset no longer runs up"

# ─── Test 5: kubelet keeps the local images the cluster was booted with ─────

echo "      - checking k3d raises kubelet's image GC ceiling for the shared host disk"

for arg in \
  '--kubelet-arg=image-gc-high-threshold=95@server:0' \
  '--kubelet-arg=image-gc-low-threshold=90@server:0'; do
  if ! grep -Fq -- "--k3s-arg \"$arg\"" <<<"$up_body"; then
    fail "up must pass --k3s-arg \"$arg\": the node shares the host disk, and the 85% default prunes the locally imported images"
  fi
done

echo "      - checking up refuses a cluster created without the image-GC thresholds"

for needle in \
  'docker inspect "k3d-$(K3D_CLUSTER)-server-0"' \
  "'image-gc-high-threshold=95'" \
  "'image-gc-low-threshold=90'" \
  'make purge && make up'; do
  if ! grep -Fq -- "$needle" <<<"$up_body"; then
    fail "up must detect an existing cluster without both kubelet image-GC thresholds and name the recreate path ($needle)"
  fi
done

echo "    - up bootstraps an empty cluster end to end"
