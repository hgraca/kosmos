#!/usr/bin/env bash
# Publishes the bucket quota policy the gateway, the storage service and the
# seed all read.
#
# One file states the default every new bucket gets; `byAccountType` is where a
# later account type overrides it. The gateway enforces it on the data path, and
# the storage service and the seed apply it to each bucket they create.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
QUOTAS_FILE="src/apps/s3-gateway/config/bucket-quotas.json"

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

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create configmap s3-gateway-bucket-quotas \
    --from-file=bucket-quotas.json="$QUOTAS_FILE" \
    --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -

echo "Added the S3 gateway bucket quota policy"
