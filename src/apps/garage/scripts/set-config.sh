#!/usr/bin/env bash
# Publishes the bucket quota policy the storage service and the seed both read.
#
# One file states the default every new bucket gets; `byAccountType` is where a
# later account type overrides it. The ConfigMap is mounted by the storage
# service, which re-reads it on every bucket creation, so a changed default
# reaches the cluster without a restart.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
QUOTAS_FILE="src/apps/garage/config/bucket-quotas.json"

if [ ! -f "$QUOTAS_FILE" ]; then
    echo "Missing quota policy: $QUOTAS_FILE" >&2
    exit 1
fi

# A quota that is absent, negative or not a number would silently mean "no limit".
if ! jq -e '.default.maxSize | type == "number" and . > 0' "$QUOTAS_FILE" >/dev/null 2>&1; then
    echo "$QUOTAS_FILE: default.maxSize must be a positive number of bytes" >&2
    exit 1
fi
if ! jq -e '.default.maxObjects | . == null or (type == "number" and . > 0)' "$QUOTAS_FILE" >/dev/null 2>&1; then
    echo "$QUOTAS_FILE: default.maxObjects must be a positive number of objects or null" >&2
    exit 1
fi
if ! jq -e '.byAccountType | type == "object"' "$QUOTAS_FILE" >/dev/null 2>&1; then
    echo "$QUOTAS_FILE: byAccountType must be an object" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create configmap garage-bucket-quotas \
    --from-file=bucket-quotas.json="$QUOTAS_FILE" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added Garage bucket quota policy"
