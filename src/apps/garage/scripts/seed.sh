#!/usr/bin/env bash
# Garage seed script.
#
# Initializes the Garage cluster layout after the StatefulSet is running.
# Assigns the single node to zone dc1 with 1G capacity.
# Idempotent — safe to run on every pass.
#
# The GitOps overlay's seed Job carries the same layout step in-cluster; this
# script stays callable by hand.

set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

fail() {
  echo "GARAGE SEED FAILED: $1" >&2
  exit 1
}

# Wait for Garage pod to be Running (Initialized) so we can exec into it.
# We wait for Running, not Ready, because the readiness probe (/health) returns
# 503 until layout is applied — creating a chicken-and-egg dependency.
# The StatefulSet was applied in the same pass, so the pod may not exist yet;
# a wait on a missing pod fails immediately instead of waiting.
for _ in $(seq 1 60); do
  kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" get pod garage-0 >/dev/null 2>&1 && break
  sleep 2
done
kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" \
  wait --for=jsonpath='{.status.phase}'=Running pod/garage-0 --timeout=120s >/dev/null

# Helper to run garage CLI inside the pod
garage_exec() {
  kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec statefulset/garage -- /garage "$@"
}

# Discover node ID (outputs: full 64-char hex node ID)
# Runs: garage node id
# The pod is Running before the daemon answers RPC, so retry until it does.
node_id_full=""
for _ in $(seq 1 30); do
  node_id_full="$(garage_exec node id 2>/dev/null || true)"
  [[ "$node_id_full" =~ ^[0-9a-f]{64}(@.*)?$ ]] && break
  sleep 2
done
# A configured rpc_public_addr appends "@addr"; layout uses the first 16 chars.
if ! [[ "$node_id_full" =~ ^[0-9a-f]{64}(@.*)?$ ]]; then
  fail "Could not discover Garage node ID"
fi
node_id="${node_id_full%%@*}"
node_id="${node_id:0:16}"

echo "Garage node ID: $node_id"

# Check current layout state
layout_output=""
layout_ok=0
for _ in $(seq 1 30); do
  if layout_output="$(garage_exec layout show 2>&1)"; then
    layout_ok=1
    break
  fi
  sleep 2
done
[ "$layout_ok" -eq 1 ] || fail "Could not read the Garage layout"

# Determine current layout version (0 if no layout applied yet)
current_version="$(echo "$layout_output" | grep -oP 'Current cluster layout version: \K[0-9]+' || echo "0")"

echo "Current layout version: $current_version"

# Idempotency check: skip if node already has the correct zone and capacity applied
if echo "$layout_output" | grep -q "$node_id" \
  && echo "$layout_output" | grep -q "dc1" \
  && echo "$layout_output" | grep -q "1G" \
  && ! echo "$layout_output" | grep -qi "staged"; then
  echo "Garage layout already applied with correct zone and capacity. Skipping."
  echo "GARAGE_SEED_STATUS=OK"
  exit 0
fi

# Assign node to zone dc1 with capacity 1G
# Runs: garage layout assign -z dc1 -c 1G <node_id>
echo "Assigning Garage node to zone dc1 with capacity 1G..."
garage_exec layout assign -z dc1 -c 1G "$node_id"

# Apply layout with incremented version
# Runs: garage layout apply --version <next_version>
next_version=$(( current_version + 1 ))
echo "Applying layout version $next_version..."
garage_exec layout apply --version "$next_version"

echo "GARAGE_SEED_STATUS=OK"
