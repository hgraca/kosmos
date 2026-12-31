#!/usr/bin/env bash
# Retires the chart the app used to ship, before any manifest of this app is
# applied.
#
# The Bitnami chart left the tree — its URL answers 403 for every user agent —
# but deleting a file does not delete the object it created. A cluster applied
# before this change still holds `HelmChart/valkey` in kube-system, and k3s keeps
# reconciling the StatefulSet it owns against the same ReadWriteOnce claim this
# module's Deployment now takes. Deleting the CR removes that StatefulSet and
# Service; a fresh cluster has nothing to remove and says so.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

if ! "${KUBECTL[@]}" -n kube-system get helmchart valkey >/dev/null 2>&1; then
    echo "No chart-managed valkey to retire"
    exit 0
fi

echo "Retiring the chart-managed valkey"
"${KUBECTL[@]}" -n kube-system delete helmchart valkey --wait=true >/dev/null

# The chart's StatefulSet is named for the chart's fullnameOverride, which was
# `valkey`, and its pods carry the instance label this module's own pods do not.
# Absent is the success case; still there after the timeout is a failure, because
# applying the replacement over a live chart writer would put two processes on
# the same append-only file.
if "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get statefulset valkey >/dev/null 2>&1; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete statefulset/valkey --timeout=180s >/dev/null ||
        { echo "ERROR: the chart's StatefulSet did not terminate" >&2; exit 1; }
fi
if [ -n "$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get pod \
    -l 'app.kubernetes.io/name=valkey,app.kubernetes.io/instance=valkey' -o name 2>/dev/null)" ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" wait --for=delete pod \
        -l 'app.kubernetes.io/name=valkey,app.kubernetes.io/instance=valkey' \
        --field-selector=status.phase!=Succeeded,status.phase!=Failed \
        --timeout=180s >/dev/null ||
        { echo "ERROR: the chart's valkey pod did not terminate" >&2; exit 1; }
fi

# Helm deletes the Service it created, and that Service carries the name every
# consumer addresses. The module's own manifests are re-applied so the name is
# never missing, whichever order the deletion landed in.
"${KUBECTL[@]}" apply -f src/apps/valkey/k8s/valkey.yaml >/dev/null

echo "Chart-managed valkey retired"
