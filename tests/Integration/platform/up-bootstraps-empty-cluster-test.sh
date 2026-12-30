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

if grep -Fq '| wc -l' <<<"$up_body"; then
  fail "up pipes the probe into wc, which hides a kubectl failure behind an empty count"
fi

grep -Fq -- '-z' <<<"$up_body" || fail "up does not branch on empty output"
grep -Fq 'exit 1' <<<"$up_body" || fail "up does not fail when the cluster state cannot be read"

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

ready_wait_line="$(body_line_of "$up_body" '$(MAKE) wait-ready')"
[ -n "$ready_wait_line" ] || fail "up no longer waits for cluster health"
[ "$bootstrap_call_line" -lt "$ready_wait_line" ] || fail "bootstrap must run BEFORE wait-ready waits on the synced cluster"

ready_message_line="$(body_line_of "$up_body" 'Cluster is up and all services are ready')"
[ -n "$ready_message_line" ] || fail "up no longer prints the readiness message"
[ "$ready_wait_line" -lt "$ready_message_line" ] || fail "wait-ready must run BEFORE the readiness message"

# ─── Test 3: bootstrap is the Argo CD hand-over ─────────────────────────────

echo "      - checking bootstrap installs the certificates and hands over to Argo CD"
bootstrap_body="$(target_body bootstrap)"
[ -n "$bootstrap_body" ] || fail "Missing bootstrap target"
grep -Fq 'certificates' <<<"$bootstrap_body" || fail "bootstrap must ensure the mkcert certificates exist"
grep -Fq 'set-certificates-secret' <<<"$bootstrap_body" || fail "bootstrap must install the certificates secrets"
grep -Fq 'src/scripts/local-bootstrap.sh' <<<"$bootstrap_body" || fail "bootstrap must run the Argo CD bootstrap script"
if grep -Fq '$(MAKE) apply APP=' <<<"$bootstrap_body"; then
  fail "bootstrap must not apply apps one by one: Argo CD reconciles gitops/local"
fi

# ─── Test 4: the storage mount is fixed and predates are refused ────────────

echo "      - checking the k3d storage mount uses the fixed in-cluster path"
grep -Fq -- '--volume "$(TALOS_CLOUD_PROJECT_ROOT)/storage:/var/lib/talos-cloud/storage@server:0"' <<<"$up_body" ||
  fail "k3d must mount the checkout storage at /var/lib/talos-cloud/storage so the committed hostPaths are fixed"
grep -Fq "'/var/lib/talos-cloud/storage'" <<<"$up_body" ||
  fail "up must refuse an existing cluster whose storage mount predates the fixed path"
grep -Fq 'make purge && make up' <<<"$up_body" ||
  fail "up must name the recreate path for a cluster with the old storage mount"

# ─── Test 5: reset does not repeat what up now does ─────────────────────────

echo "      - checking reset runs up, tests and creds without repeating apply or seed"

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
  fail "reset still runs seed, which the seeder CronJob performs"
fi

grep -Eq '(^|[[:space:]])up([[:space:]]|$)' <<<"$reset_rule" || fail "reset no longer runs up"

# ─── Test 6: kubelet keeps the local images the cluster was booted with ─────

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
